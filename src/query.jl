# Command construction and CSV/DataFrame marshalling.

"""
    run_raw(reg, query) -> String

Run a raw DB-native reggression command and return the native string output.
Throws `ReggressionError` when the native side reports an error.

This is the escape hatch for new commands before a typed wrapper exists.
"""
function run_raw(reg::ReggressionSession, query::AbstractString)
    initialize()
    lock(_rts_lock) do
        status = Ref{Cint}(0)
        ptr = ccall(_sym(:reggression_run), Ptr{UInt8},
            (Cstring, Cstring, Cstring, Cstring, Cstring, Cstring, Cstring,
             Cint, Cint, Cint, Cstring, Ptr{Cint}),
            query, reg.dataset, reg.test_data, loss_arg(reg), "", "",
            reg.parse_csv, Cint(reg.parse_params), 0, 0,
            join(reg.varnames, ","), status)
        out = _take_string(ptr)
        status[] == 0 || throw(ReggressionError(out))
        return out
    end
end

"""
    run_query(reg, query; dataframe=true)

Run a command and parse a regular tabular result into a `DataFrame`. Set
`dataframe=false` to return the raw string (messages, sectioned profile data,
ID lists).
"""
function run_query(reg::ReggressionSession, query::AbstractString;
                   dataframe::Bool = true)
    raw = run_raw(reg, query)
    dataframe || return raw

    s = strip(raw)
    isempty(s) && return DataFrame()

    df = try
        CSV.read(IOBuffer(s), DataFrame)
    catch e
        throw(ReggressionError(
            "could not parse native output as a table: " *
            sprint(showerror, e) * "\n" * s))
    end

    if reg.simple_output
        cols = String[]
        "Id" in names(df) && push!(cols, "Id")
        "Latex" in names(df) && push!(cols, "Latex")
        "Expression" in names(df) && push!(cols, "Expression")
        "Fitness" in names(df) && push!(cols, "Fitness")
        if "Id" in cols && "Fitness" in cols &&
           ("Latex" in cols || "Expression" in cols)
            return df[:, cols]
        end
    end
    return df
end

"""
    top(reg, n=5; filters=String[], criteria=:fitness, pattern="",
        root=false, negate=false, ci=false, data=nothing) -> DataFrame

Return the top `n` e-classes by `criteria` (`:fitness` or `:dl`).

`filters` are strings such as `"size < 10"`, `"parameters <= 3"`, `"cost=5"`.
`pattern` uses reggression's pattern syntax (`x0`, `t0`, wildcard `v0`).
With `ci=true`, profile-likelihood confidence intervals are appended using
`data` (defaults to the session dataset).
"""
function top(reg::ReggressionSession, n::Integer = 5;
             filters = String[],
             criteria = :fitness,
             pattern::AbstractString = "",
             root::Bool = false,
             negate::Bool = false,
             ci::Bool = false,
             data = nothing)
    criteria = Symbol(criteria)
    criteria in (:fitness, :dl) || throw(ArgumentError(
        "criteria must be :fitness or :dl"))
    filters = filters isa AbstractString ? [filters] : filters
    datafile = something(data, reg.dataset)

    if isempty(pattern)
        cistr = ci ? " with ci" : ""
        datastr = ci ? " data $datafile" : ""
        filt = isempty(filters) ? "" :
            " " * join(("[$f]" for f in filters), " ")
        query = "top $(_db_spec(reg)) $(reg.dataset_name) $n$filt$cistr$datastr"
        return run_query(reg, query)
    else
        rootstr = root ? " root" : ""
        notstr = negate ? " not" : ""
        cistr = ci ? " ci" : ""
        datastr = ci ? " data $datafile" : ""
        query = "top-pattern $(_db_spec(reg)) $(reg.dataset_name) $n " *
                "$pattern$rootstr$notstr$cistr$datastr"
        return run_query(reg, query)
    end
end

"""
    InsertResult(eid, existed)

Result of [`db_insert!`](@ref). `existed` is `true` when the expression's root
e-class was already structurally present in the graph before this call.
"""
struct InsertResult
    eid::Int
    existed::Bool
end

Base.show(io::IO, r::InsertResult) =
    print(io, "InsertResult(eid=", r.eid, ", existed=", r.existed, ")")

isnew(r::InsertResult) = !r.existed

"""
    db_insert!(reg, expr; alg="TIR", fname="", fit_db="") -> InsertResult

Insert one expression into the DB-backed e-graph, without fitting it. Returns
the root e-class id and whether the expression already existed (structurally)
before the call. `alg` selects the parser (`TIR`, `HL`, `OPERON`, `BINGO`,
`GOMEA`, `PYSR`, `SBP`, `EPLEX`, `NEOGP`).

This is the local eggp delta: the subgraph is written through and
content-addressed, so repeated inserts of the same expression return the same
`eid` with `existed=true`. Evaluate the expression and record its fitness with
[`set_fit!`](@ref) before it appears in [`top`](@ref).
"""
function db_insert!(reg::ReggressionSession, expr::AbstractString;
                    alg::AbstractString = "TIR",
                    fname::AbstractString = "",
                    fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    out = strip(run_raw(reg, "insert-check $spec $(reg.dataset_name) $alg $expr"))
    parts = split(out, ',')
    length(parts) == 2 || throw(ReggressionError("insert failed: $out"))
    eid = tryparse(Int, parts[1])
    existed = tryparse(Int, parts[2])
    (eid === nothing || existed === nothing) &&
        throw(ReggressionError("insert failed: $out"))
    return InsertResult(eid, existed != 0)
end

"""
    set_fit!(reg; eid, fitness, fname="", fit_db="") -> String

Record the fitness of one e-class in `dataset_fit`, so an expression inserted
with [`db_insert!`](@ref) can be ranked by [`top`](@ref).
"""
function set_fit!(reg::ReggressionSession; eid::Integer, fitness::Real,
                  fname::AbstractString = "", fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    return run_raw(reg, "set-fit $spec $(reg.dataset_name) $eid $fitness")
end

function _copy_db(src::String, dst::String)
    isfile(src) || throw(ReggressionError("database does not exist: $src"))
    for suffix in ("", "-wal", "-shm")
        from = src * suffix
        isfile(from) || continue
        cp(from, dst * suffix; force = true)
    end
    return nothing
end

"""
    persist!(reg; fname="", fit_db="") -> String

Make a file-level snapshot of the session's SQLite database(s).

In DB-native mode the e-graph already lives in `reg.db`, so no Haskell
`persist` round-trip is needed (that command writes the in-memory graph, which
is empty in DB-native mode). This copies the main DB plus any `-wal`/`-shm`
files to `fname` (and the fit DB to `fit_db` when split).
"""
function persist!(reg::ReggressionSession; fname::AbstractString = "",
                  fit_db::AbstractString = "")
    dst = isempty(fname) ? reg.db : String(fname)
    copied = false

    if normpath(dst) != normpath(reg.db)
        _copy_db(reg.db, dst)
        copied = true
    end

    fd = String(fit_db)
    if !isempty(fd) && normpath(fd) != normpath(reg.fit_db)
        isempty(reg.fit_db) && throw(ArgumentError(
            "session has no fit DB to copy"))
        _copy_db(reg.fit_db, fd)
        copied = true
    end

    return copied ? "e-graph copied to $dst" :
        "e-graph already persisted at $(reg.db)"
end
