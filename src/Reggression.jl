module Reggression

using CSV
using DataFrames
import Libdl

include("library.jl")
include("session.jl")
include("query.jl")

export ReggressionSession,
       ReggressionError,
       initialize,
       set_library!,
       native_version,
       version,
       run_raw,
       run_query,
       top,
       persist!,
       InsertResult,
       db_insert!,
       isnew,
       set_fit!,
       ruleset_arg,
       eqsat,
       eqsat_frontier,
       canonical_eid,
       all_expressions,
       get_nexpressions,
       report,
       normalize_expression,
       fitness_lookup,
       set_simple_output!,
       set_varnames!

end # module Reggression
