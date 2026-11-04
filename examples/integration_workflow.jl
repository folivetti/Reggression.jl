#!/usr/bin/env julia
#
# End-to-end integration example:
#
#   1. Generate candidate expressions (replace `generate_candidates` with your
#      generator).
#   2. For each candidate, use `db_insert!` to check/insert in one call.
#      `InsertResult.existed == true` means it was already in the e-graph; skip.
#      Otherwise the new eid is queued for expansion.
#   3. Expand the queued frontier with equality saturation.
#   4. Enumerate all canonical expressions after eqsat.
#   5. Look up their real fitness in an *independently built* fitted e-graph DB
#      using the canonical `Key` (eids are NOT portable between independent DBs).
#
# Usage (from Reggression.jl/):
#   julia --project=. examples/integration_workflow.jl
#
# The package auto-discovers the sibling reggression Cabal build. Override with
#   REGRESSION_LIB=/path/to/libreggression_capi.so julia --project=. examples/integration_workflow.jl

using Reggression
using DataFrames

if haskey(ENV, "REGRESSION_LIB")
    set_library!(ENV["REGRESSION_LIB"])
end

const DATASET = joinpath(@__DIR__, "..", "test", "data", "sine.csv")

# ---------------------------------------------------------------------------
# 1. Candidate generator
# ---------------------------------------------------------------------------
# Replace this with your own generator. Duplicates and parenthesised variants
# are intentional, to exercise `InsertResult.existed`.
function generate_candidates()
    return [
        "t0 * x0",
        "t0 + x0",
        "sin(x0)",
        "t0 * x0",          # duplicate
        "(t0 * x0)",        # duplicate spelling
        "t0 * x0 + t1",
        "cos(x0)",          # not present in the fitted DB
        "t0 * sin(x0)",
        "t0 + x0",          # duplicate
        "exp(x0)",
        "t0 * x0",          # duplicate
    ]
end

# ---------------------------------------------------------------------------
# 2. Build an independent fitted DB (simulation)
# ---------------------------------------------------------------------------
# In your pipeline this DB already exists. Here we build it in a different
# insertion order, with extra unfitted expressions, so its eids differ from
# the eqsat DB. The values stand in for real fitted fitness.
const KNOWN_FITNESS = Dict(
    "t0 * x0"      => 0.91,
    "t0 + x0"      => 0.55,
    "sin(x0)"      => 0.72,
    "t0 * x0 + t1" => 0.63,
    "t0 * sin(x0)" => 0.81,
    "exp(x0)"      => 0.40,
)

function build_fitted_db(path)
    reg = ReggressionSession(DATASET; db = path, dataset_name = "sine")
    fitted_eids = Dict{String,Int}()

    # Extra structure first: shifts eids relative to the eqsat DB.
    db_insert!(reg, "x0")
    db_insert!(reg, "cos(x0)")

    # Insert the fitted expressions in a deliberately different order.
    for expr in reverse(sort(collect(keys(KNOWN_FITNESS))))
        res = db_insert!(reg, expr)
        set_fit!(reg; eid = res.eid, fitness = KNOWN_FITNESS[expr])
        fitted_eids[expr] = res.eid
    end
    return reg, fitted_eids
end

# ---------------------------------------------------------------------------
# Main workflow
# ---------------------------------------------------------------------------
mktempdir() do dir
    eqdb  = joinpath(dir, "eqsat.db")
    fitdb = joinpath(dir, "fitted.db")

    eq = ReggressionSession(DATASET; db = eqdb, dataset_name = "sine")
    fitted, fitted_eids = build_fitted_db(fitdb)

    try
        println("== 1. insert candidates, skipping already-visited expressions ==")
        candidates = generate_candidates()
        queue = Int[]
        skipped = 0

        # Process in batches to model "insert now, expand later".
        for (batch_no, batch) in enumerate(Iterators.partition(candidates, 4))
            println("\nbatch ", batch_no, ":")
            for expr in batch
                res = db_insert!(eq, expr)
                if res.existed
                    skipped += 1
                    println("  skip   ", rpad(expr, 14), " -> eid ", res.eid)
                else
                    push!(queue, res.eid)
                    println("  insert ", rpad(expr, 14), " -> eid ", res.eid)
                end
            end

            # 3. Expand the frontier accumulated by this batch.
            println("  eqsat frontier: ", eqsat_frontier(eq; iterations = 2))
        end

        println("\ninserted: ", length(queue), ", skipped duplicates: ", skipped)
        @assert skipped > 0
        @assert !isempty(queue)

        # Eids saved before eqsat may have been merged; canonicalise them.
        canonical_queue = unique(canonical_eid(eq, eid) for eid in queue)
        println("queue eids:            ", queue)
        println("canonical queue eids:  ", canonical_queue)

        # Show equivalent variants for one queued class.
        if !isempty(canonical_queue)
            println("\nvariant expressions for eid ", canonical_queue[1], ": ",
                    get_nexpressions(eq, canonical_queue[1]; n = 5))
        end

        # -------------------------------------------------------------------
        # 4. Enumerate canonical expressions after eqsat
        # -------------------------------------------------------------------
        exprs = all_expressions(eq; limit = 10_000)
        println("\n== 2. canonical expressions in the eqsat DB ==")
        println(exprs)

        # Leaves are canonical classes too; keep non-trivial roots for the join.
        roots = exprs[exprs.Size .> 1, :]

        # -------------------------------------------------------------------
        # 5. Join to the independent fitted DB by canonical Key
        # -------------------------------------------------------------------
        lookup = fitness_lookup(fitted)
        println("\n== 3. fitted lookup (Key => Fitness) ==")
        for (k, v) in sort(collect(lookup))
            println("  ", k, " => ", v)
        end

        joined = DataFrame(Id = Int[], Expression = String[], Size = Int[],
                           Key = String[], Fitness = Union{Missing,Float64}[])
        for row in eachrow(roots)
            fit = get(lookup, string(row.Key), missing)
            push!(joined, (row.Id, string(row.Expression), row.Size,
                           string(row.Key), fit))
        end

        println("\n== 4. canonical eqsat expressions joined to fitted fitness ==")
        println(joined)

        matched = joined[.!ismissing.(joined.Fitness), :]
        missing_rows = joined[ismissing.(joined.Fitness), :]
        println("\nmatched: ", nrow(matched), ", not found in fitted DB: ",
                nrow(missing_rows))

        if !isempty(missing_rows)
            println("not found: ", unique(string.(missing_rows.Expression)))
        end

        @assert !isempty(matched) "no canonical expression matched the fitted DB"

        # Sanity check: the simple product must match even though the fitted DB
        # inserted it under a different eid and prints it as (x0 * t0).
        prod_idx = findfirst(e -> occursin("*", string(e)) &&
                                  occursin("x0", string(e)) &&
                                  occursin("t0", string(e)),
                             joined.Expression)
        @assert prod_idx !== nothing
        @assert !ismissing(joined.Fitness[prod_idx]) "t0*x0 did not match"
        @assert joined.Fitness[prod_idx] == 0.91

        # The report wrapper is available for a fitted eid (metrics are NaN here
        # because this example only stores fitness, not theta).
        println("\n== 5. report for the fitted t0*x0 eid ==")
        println(report(fitted, fitted_eids["t0 * x0"]))

        println("\nexample: OK")
        println("  eqsat DB:  ", eqdb)
        println("  fitted DB: ", fitdb, " (independent eid space)")
    finally
        close(eq)
        close(fitted)
    end
end
