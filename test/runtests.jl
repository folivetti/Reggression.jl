using Test
using Reggression
using DataFrames

const LIB = get(ENV, "REGRESSION_LIB", "")
isempty(LIB) || set_library!(LIB)  # otherwise use the package's auto-discovery

const DATASET = joinpath(@__DIR__, "data", "sine.csv")

@testset "Reggression M1" begin
    @testset "version" begin
        v = native_version()
        @test v isa VersionNumber
        @test v >= v"2.5.0"
        @test version() == v
    end

    mktempdir() do dir
        db = joinpath(dir, "test.db")
        reg = ReggressionSession(DATASET; db = db, loss = :MSE)

        @test occursin("ReggressionSession", sprint(show, reg))
        @test reg.dataset_name == "sine"
        @test reg.varnames == ["x", "y"]
        @test Reggression.loss_arg(reg) == "MSE"
        @test Reggression._db_spec(reg) == db

        @testset "insert + top" begin
            first_insert = db_insert!(reg, "t0 * x0")
            @test first_insert isa InsertResult
            @test first_insert.eid >= 0
            @test !first_insert.existed
            @test isnew(first_insert)
            eid = first_insert.eid

            # Re-inserting the same expression (even with different parens)
            # must return the same e-class and report existed=true, without
            # fitting.
            again = db_insert!(reg, "t0 * x0")
            @test again.eid == eid
            @test again.existed
            @test !isnew(again)

            parenthesised = db_insert!(reg, "(t0 * x0)")
            @test parenthesised.eid == eid
            @test parenthesised.existed

            other = db_insert!(reg, "t0 + x0")
            @test other.eid != eid
            @test !other.existed

            msg = set_fit!(reg; eid = eid, fitness = 0.9)
            @test occursin("db-set-fit", msg)

            df = top(reg, 5)
            @test df isa DataFrame
            @test names(df) == ["Id", "Expression", "Fitness"]
            @test df.Id[1] == eid
            @test occursin("x0", df.Expression[1])
            @test df.Fitness[1] == 0.9

            # filters and criteria should at least produce a valid query
            filtered = top(reg, 5; filters = ["size <= 10"], criteria = :fitness)
            @test filtered isa DataFrame
            @test names(filtered) == ["Id", "Expression", "Fitness"]

            # pattern form
            patterned = top(reg, 5; pattern = "v0 * x0", root = false)
            @test patterned isa DataFrame
            @test !isempty(patterned)

            raw = run_query(reg, "top $(Reggression._db_spec(reg)) $(reg.dataset_name) 5";
                            dataframe = false)
            @test occursin("Id,Expression", raw)
        end

        @testset "simple output" begin
            @test set_simple_output!(reg, true) === reg
            df = top(reg, 5)
            @test names(df) == ["Id", "Expression", "Fitness"]
            set_simple_output!(reg, false)
        end

        @testset "error path" begin
            missing_db = joinpath(dir, "no-such-dir", "missing.db")
            @test_throws ReggressionError run_raw(
                reg, "top $missing_db $(reg.dataset_name) 5")
        end

        @testset "persist snapshot" begin
            snapshot = joinpath(dir, "snapshot.db")
            msg = persist!(reg; fname = snapshot)
            @test occursin("copied", msg)
            @test isfile(snapshot)

            copy_reg = ReggressionSession(DATASET; db = snapshot,
                                          dataset_name = reg.dataset_name)
            try
                df = top(copy_reg, 5)
                @test !isempty(df)
                @test occursin("x0", df.Expression[1])
            finally
                close(copy_reg)
            end
        end

        close(reg)
        @test isdir(dirname(db))  # explicit db dir is owned by the caller
    end

    @testset "temporary session DB" begin
        reg = ReggressionSession(DATASET)
        owned = reg.owned_dir
        @test owned !== nothing
        @test isdir(owned)
        close(reg)
        @test !isdir(owned)
    end
end
