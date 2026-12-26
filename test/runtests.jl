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

    @testset "eqsat wrappers + independent fitted join" begin
        mktempdir() do dir
            eqdb = joinpath(dir, "eq.db")
            eq = ReggressionSession(DATASET; db = eqdb, dataset_name = "sine")
            try
                a = db_insert!(eq, "t0 * x0")
                b = db_insert!(eq, "t0 + x0")
                @test !a.existed && !b.existed

                @test canonical_eid(eq, a.eid) == a.eid
                @test_throws ReggressionError canonical_eid(eq, 999999)

                variants = get_nexpressions(eq, a.eid; n = 5)
                @test variants isa Vector{String}
                @test any(occursin("x0", v) for v in variants)

                # Display options mirror the Python getNExpressions API.
                perms = get_nexpressions(eq, a.eid; n = 10, permutations = true)
                @test perms isa Vector{String}
                @test length(perms) >= length(variants)
                @test any(occursin("x0", v) for v in perms)
                @test get_nexpressions(eq, a.eid; n = 10,
                                       permutations = "off") isa Vector{String}
                @test get_nexpressions(eq, a.eid; n = 10, as_div = true,
                                       as_sqr = true) isa Vector{String}
                # t0 * x0 has size 3; a tighter bound prunes it entirely.
                @test isempty(get_nexpressions(eq, a.eid; n = 5, maxlen = 2))
                @test !isempty(get_nexpressions(eq, a.eid; n = 5, maxlen = 3))

                # Ruleset specs: builtin name, inline rule(s), rule vector,
                # @FILE, and an unknown spec (reported as a native message).
                @test Reggression.ruleset_arg("default") == "default"
                @test Reggression.ruleset_arg(["x + 0 -> x", "x * 1 -> x"]) ==
                      "x + 0 -> x; x * 1 -> x"

                msg = eqsat(eq; iterations = 1)
                @test occursin("db-eqsat", msg)

                msg = eqsat(eq; iterations = 1, ruleset = "x + 0 -> x")
                @test occursin("db-eqsat", msg)

                msg = eqsat(eq; iterations = 1,
                            ruleset = ["x + 0 -> x", "x * 1 -> x"])
                @test occursin("db-eqsat", msg)

                rules_file = joinpath(dir, "custom_rules.txt")
                write(rules_file, "# custom rules\nx + 0 -> x\nx * 1 -> x\n")
                msg = eqsat(eq; iterations = 1, ruleset = "@$rules_file")
                @test occursin("db-eqsat", msg)

                msg = eqsat(eq; iterations = 1, ruleset = "no-such-ruleset")
                @test occursin("failed", msg)

                msg = eqsat_frontier(eq; iterations = 1)
                @test occursin("re-saturated", msg)

                msg = eqsat_frontier(eq; iterations = 1,
                                     ruleset = ["x + 0 -> x", "x * 1 -> x"])
                @test occursin("re-saturated", msg)

                # Eids saved before eqsat can still be resolved.
                @test canonical_eid(eq, a.eid) isa Int
                @test get_nexpressions(eq, a.eid; n = 5) isa Vector{String}

                exprs = all_expressions(eq; limit = 100)
                @test names(exprs) == ["Id", "Expression", "Size", "Key"]
                @test !isempty(exprs)
                @test any(occursin("x0", string(e)) for e in exprs.Expression)

                # Independently built fitted DB: insert a non-trivial leaf
                # first so its eid assignment differs from the eqsat DB.
                fitdb = joinpath(dir, "fitted.db")
                fitted = ReggressionSession(DATASET; db = fitdb,
                                            dataset_name = "sine")
                try
                    db_insert!(fitted, "sin(x0)")
                    f1 = db_insert!(fitted, "t0 * x0")
                    f2 = db_insert!(fitted, "t0 + x0")
                    @test f1.eid != a.eid || f2.eid != b.eid

                    set_fit!(fitted; eid = f1.eid, fitness = 0.8)
                    set_fit!(fitted; eid = f2.eid, fitness = 0.4)

                    rep = report(fitted, f1.eid)
                    @test rep isa String
                    @test occursin("Fitness", rep)

                    lookup = fitness_lookup(fitted)
                    @test !isempty(lookup)
                    @test normalize_expression("(t0 * x0)") ==
                          normalize_expression("(t5 * x0)")

                    idx = findfirst(e -> occursin("*", string(e)) &&
                                          occursin("x0", string(e)) &&
                                          occursin("t0", string(e)),
                                    exprs.Expression)
                    @test idx !== nothing
                    @test get(lookup, string(exprs.Key[idx]), missing) == 0.8

                    idx2 = findfirst(e -> occursin("+", string(e)) &&
                                           occursin("x0", string(e)) &&
                                           occursin("t0", string(e)),
                                     exprs.Expression)
                    @test idx2 !== nothing
                    @test get(lookup, string(exprs.Key[idx2]), missing) == 0.4
                finally
                    close(fitted)
                end
            finally
                close(eq)
            end
        end
    end
end
