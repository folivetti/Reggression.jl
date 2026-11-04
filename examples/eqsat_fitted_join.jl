#!/usr/bin/env julia
#
# Workflow:
#   1. Insert generated expressions into an eqsat e-graph, using `existed` to
#      skip duplicates.
#   2. Re-saturate the frontier.
#   3. Enumerate canonical expressions after eqsat.
#   4. Join them to an *independently built* fitted e-graph DB by normalized
#      expression string (eids are not portable between independent DBs).
#
# Usage (from Reggression.jl/):
#   julia --project=. examples/eqsat_fitted_join.jl

using Reggression
using DataFrames

if haskey(ENV, "REGRESSION_LIB")
    set_library!(ENV["REGRESSION_LIB"])
end

const DATASET = joinpath(@__DIR__, "..", "test", "data", "sine.csv")

mktempdir() do dir
    eqdb = joinpath(dir, "eqsat.db")
    eq = ReggressionSession(DATASET; db = eqdb, dataset_name = "sine")

    fitdb = joinpath(dir, "fitted.db")
    fitted = ReggressionSession(DATASET; db = fitdb, dataset_name = "sine")

    try
        println("== 1. insert generated expressions ==")
        queue = Int[]
        for expr in ("t0 * x0", "t0 + x0", "t0 * x0", "t0 + x0")
            res = db_insert!(eq, expr)
            println(rpad(expr, 12), " -> ", res)
            res.existed || push!(queue, res.eid)
        end
        println("queue (new eids): ", queue)

        println("\n== 2. canonical ids and variants ==")
        for eid in queue
            ceid = canonical_eid(eq, eid)
            variants = get_nexpressions(eq, eid; n = 5)
            println("eid ", eid, " -> canonical ", ceid, ", variants: ", variants)
        end

        println("\n== 3. frontier equality saturation ==")
        println(eqsat_frontier(eq; iterations = 2))

        exprs = all_expressions(eq; limit = 100)
        println("\ncanonical expressions from the eqsat DB:")
        println(exprs)

        println("\n== 4. independent fitted DB ==")
        # Insert an extra expression first so this DB gets a different eid
        # assignment than the eqsat DB.
        db_insert!(fitted, "sin(x0)")
        f1 = db_insert!(fitted, "t0 * x0")
        f2 = db_insert!(fitted, "t0 + x0")
        set_fit!(fitted; eid = f1.eid, fitness = 0.8)
        set_fit!(fitted; eid = f2.eid, fitness = 0.4)
        println("fitted eids: t0*x0 -> ", f1.eid, ", t0+x0 -> ", f2.eid)
        println("eqsat  eids: t0*x0 -> ", queue[1], ", t0+x0 -> ", queue[2],
                " (different id space)")

        lookup = fitness_lookup(fitted)
        println("\nfitted lookup keys:")
        for (k, v) in sort(collect(lookup))
            println("  ", k, " => ", v)
        end

        # all_expressions includes leaves; keep non-trivial representatives.
        # The Key column is canonical across the two independent DBs.
        roots = exprs[exprs.Size .> 1, :]
        rows = DataFrame(Id = Int[], Expression = String[],
                         Key = String[], Fitness = Union{Missing,Float64}[])
        for row in eachrow(roots)
            fit = get(lookup, string(row.Key), missing)
            push!(rows, (row.Id, string(row.Expression), string(row.Key), fit))
        end
        println("\n== 5. canonical eqsat expressions joined to fitted fitness ==")
        println(rows)

        @assert any(!ismissing, rows.Fitness) "no fitted expression matched"
        println("\nreport for the fitted t0*x0 eid:\n", report(fitted, f1.eid))
        println("\nexample: OK (eqsat DB ", eqdb, ", fitted DB ", fitdb, ")")
    finally
        close(eq)
        close(fitted)
    end
end
