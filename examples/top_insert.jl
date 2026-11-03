#!/usr/bin/env julia
#
# Example: insert expressions without fitting, use the returned `existed` flag
# to detect duplicates, then record fitness and query the top expressions.
#
# Usage (from Reggression.jl/):
#   julia --project=. examples/top_insert.jl
#
# The package auto-discovers the sibling reggression Cabal build. Override with:
#   REGRESSION_LIB=/path/to/libreggression_capi.so julia --project=. examples/top_insert.jl

using Reggression
using DataFrames

# Optional explicit library path. Without it, Reggression finds the newest
# ../reggression/dist-newstyle/.../libreggression_capi library.
if haskey(ENV, "REGRESSION_LIB")
    set_library!(ENV["REGRESSION_LIB"])
end

const DATASET = joinpath(@__DIR__, "..", "test", "data", "sine.csv")

println("reggression native version: ", native_version())

mktempdir() do dir
    db = joinpath(dir, "example.db")
    reg = ReggressionSession(DATASET; db = db, loss = :MSE,
                             dataset_name = "sine")

    try
        println("\n== insert ==")
        a = db_insert!(reg, "t0 * x0")
        println("first  insert t0 * x0   -> ", a, "  (isnew=", isnew(a), ")")

        b = db_insert!(reg, "t0 * x0")
        println("second insert t0 * x0   -> ", b, "  (isnew=", isnew(b), ")")

        c = db_insert!(reg, "(t0 * x0)")
        println("variant  insert (t0*x0) -> ", c, "  (isnew=", isnew(c), ")")

        d = db_insert!(reg, "t0 + x0")
        println("different insert t0+x0  -> ", d, "  (isnew=", isnew(d), ")")

        @assert a.eid == b.eid == c.eid
        @assert !a.existed && b.existed && c.existed
        @assert d.eid != a.eid && !d.existed

        println("\n== fit (only the first expression) ==")
        println(set_fit!(reg; eid = a.eid, fitness = 0.9))

        println("\n== top ==")
        println(top(reg, 5))

        println("\n== top with a filter ==")
        println(top(reg, 5; filters = ["size <= 10"]))

        println("\n== top with a pattern ==")
        println(top(reg, 5; pattern = "v0 * x0"))

        println("\n== raw native output ==")
        println(run_raw(reg, "top $(Reggression._db_spec(reg)) $(reg.dataset_name) 5"))

        println("\nexample: OK (DB was ", db, ")")
    finally
        close(reg)
    end
end
