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
    db_insert!(reg, expr; alg="TIR", relab=true, fname="", fit_db="") -> InsertResult

Insert one expression into the DB-backed e-graph, without fitting it. Returns
the root e-class id and whether the expression already existed (structurally)
before the call. `alg` selects the parser (`TIR`, `HL`, `OPERON`, `BINGO`,
`GOMEA`, `PYSR`, `SBP`, `EPLEX`, `NEOGP`).

`relab` controls the parameter labeling: with `relab=true` (the default) the
parameter indices are relabeled per occurrence (so `t0 + t0` arrives as two
distinct parameters); with `relab=false`, `t<N>` is exactly `Param N`, no
relabeling -- repeated `tN` labels stay shared and a printed form can be
re-inserted verbatim into its own e-class (round-trip closure).

This is the local eggp delta: the subgraph is written through and
content-addressed, so repeated inserts of the same expression return the same
`eid` with `existed=true`. Evaluate the expression and record its fitness with
[`set_fit!`](@ref) before it appears in [`top`](@ref).
"""
function db_insert!(reg::ReggressionSession, expr::AbstractString;
                    alg::AbstractString = "TIR",
                    relab::Bool = true,
                    fname::AbstractString = "",
                    fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    alg_arg = relab ? String(alg) : "$(alg)-PARAMS"
    out = strip(run_raw(reg, "insert-check $spec $(reg.dataset_name) $alg_arg $expr"))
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

"""
    ruleset_arg(ruleset) -> String

Normalise a ruleset spec into its command-string form. Accepts a builtin rule
set name (`"default"`, `"params"`, `"simple"`, `"constant"`, `"basic"`,
`"fun"`, `"merge-only"`), `"@FILE"` with one rule per line (`"#"` comments), a
single inline rule string, or a collection of rule strings (joined with `";"`).
"""
ruleset_arg(ruleset::AbstractString) = String(ruleset)
ruleset_arg(ruleset) = join(String.(ruleset), "; ")

"""
    eqsat(reg; iterations=1, ruleset="default", fname="", fit_db="") -> String

Run `iterations` steps of equality saturation over the whole DB-backed
e-graph. Returns the native status message.

`ruleset` selects the equivalence rules (see [`ruleset_arg`](@ref)):

- a builtin rule set name: `"default"`, `"params"`, `"simple"`, `"constant"`,
  `"basic"`, `"fun"` or `"merge-only"`;
- `"@FILE"`: a text file with one rule per line (`"#"` comments);
- a rule string or a vector of rule strings (joined with `";"`),
  e.g. `"x + 0 -> x; log(exp(x)) <=> x"`.

A rule is written `lhs -> rhs` (one-way) or `lhs <=> rhs` (bidirectional),
optionally with conditions on the matched wildcards:
`"x / x -> 1 | isNotZero(x)"`. Patterns use the usual expression syntax where
`x<i>` is variable *i*, `t<i>` is parameter *i*, and single letters (or `v<i>`)
are wildcards. `...` matches the remaining factors of a product (or summands of
a sum) of any arity, e.g. `exp(v1) * ... -> recip(exp(negate(v1))) * ...`
rewrites the `exp` factor inside any product. Known conditions: `isConst`,
`isConstPos`, `isNotParam`, `isNotZero`, `isEven`, `isInteger`, `isPositive`,
`isValid`.

Note: this does not guarantee saturation; each rule is applied sequentially
and large e-graphs can take some seconds.
"""
function eqsat(reg::ReggressionSession; iterations::Integer = 1,
               ruleset = "default",
               fname::AbstractString = "",
               fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    return run_raw(reg,
        "eqsat $spec $(reg.dataset_name) $iterations $(ruleset_arg(ruleset))")
end

"""
    eqsat_frontier(reg; iterations=10, ruleset="default",
                   fname="", fit_db="") -> String

Re-saturate only the frontier of the e-graph: the classes created or merged
since the last pass. Use this after a batch of `db_insert!` calls instead of a
full [`eqsat`](@ref). `ruleset` accepts the same specs as [`eqsat`](@ref)
(builtin name, `"@FILE"`, inline rule string, or a vector of rules).
"""
function eqsat_frontier(reg::ReggressionSession; iterations::Integer = 10,
                        ruleset = "default",
                        fname::AbstractString = "",
                        fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    return run_raw(reg,
        "eqsat-frontier $spec $(reg.dataset_name) $iterations $(ruleset_arg(ruleset))")
end

"""
    canonical_eid(reg, eid; fname="", fit_db="") -> Int

Resolve `eid` to its canonical representative after equality saturation.
Throws `ReggressionError` when the e-class does not exist.
"""
function canonical_eid(reg::ReggressionSession, eid::Integer;
                       fname::AbstractString = "",
                       fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    out = strip(run_raw(reg,
        "canonical-eid $spec $(reg.dataset_name) $eid"))
    ceid = tryparse(Int, out)
    ceid === nothing &&
        throw(ReggressionError("canonical-eid failed: $out"))
    return ceid
end

"""
    all_expressions(reg; limit=0, fname="", fit_db="") -> DataFrame

Enumerate canonical e-classes and their best expression as
`Id,Expression,Size,Key`. `Key` is a commutative/associative canonical key
(parameters relabelled, `Add`/`Mul` operands sorted), suitable for joining
against [`fitness_lookup`](@ref) from an independently built fitted DB.
`limit <= 0` means all canonical classes.

For large e-graphs this can return a large table; use `limit` or follow up with
your own filtering.
"""
function all_expressions(reg::ReggressionSession; limit::Integer = 0,
                         fname::AbstractString = "",
                         fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    return run_query(reg,
        "canonical-expressions $spec $(reg.dataset_name) $limit")
end

"""
    get_nexpressions(reg, eid; n=10, permutations=false, as_div=false,
                     as_sqr=false, maxlen=0, canonicalize=true,
                     fname="", fit_db="") -> Vector{String}

Return up to `n` expression variants from the e-class `eid`. The expressions
are enumerated by crossing the e-node alternatives of the e-class and its
sub-classes (so rewritten equivalents show up here), deduplicated by their
printed form. By default the id is canonicalised first, so this is safe to call
with eids saved before an equality-saturation merge.

Options:

- `permutations`: `true` or `"permutations"` also displays the distinct
  orderings of the children of every sum and product in each expression
  (e.g. `x + 2*x + log(x)`, `2*x + x + log(x)`, ...), natural order first;
  `false` or `"off"` displays each expression once.
- `as_div`: render `Recip` factors inside products as division, paired with
  the factor before them (`Mul[x, y, Recip z]` renders as `x * (y / z)`), so
  permuted orderings stay distinct.
- `as_sqr`: render squares as `SQR(x)` instead of `(x ^ 2.0)`.
- `maxlen`: maximum expression size (0 = no limit), counted as the number of
  nodes as written; larger expressions are pruned while enumerating.
"""
function get_nexpressions(reg::ReggressionSession, eid::Integer; n::Integer = 10,
                          permutations = false,
                          as_div::Bool = false,
                          as_sqr::Bool = false,
                          maxlen::Integer = 0,
                          canonicalize::Bool = true,
                          fname::AbstractString = "",
                          fit_db::AbstractString = "")
    db = isempty(fname) ? reg.db : String(fname)
    fd = isempty(fit_db) ? reg.fit_db : String(fit_db)
    spec = isempty(fd) ? db : "$db:$fd"
    eid = canonicalize ? canonical_eid(reg, eid; fname = db, fit_db = fd) : eid

    opts = String[]
    if permutations isa Bool
        push!(opts, permutations ? "permutations" : "off")
    else
        push!(opts, String(permutations))
    end
    as_div && push!(opts, "div")
    as_sqr && push!(opts, "sqr")
    maxlen > 0 && push!(opts, "maxlen=$(Int(maxlen))")

    out = strip(run_raw(reg,
        "getNExprs $spec $(reg.dataset_name) $n $eid $(join(opts, ' '))"))
    lines = isempty(out) ? String[] : String.(split(out, '\n'))
    isempty(lines) && return String[]
    return first(lines) == "Expression" ? lines[2:end] : lines
end

"""
    report(reg, eid; ci=false, data=nothing, test_data=nothing,
           loss=nothing) -> String

Return the native report for `eid` (expression, metrics, fitness, and
optionally profile-likelihood CIs). The native report is a ragged key/value
text block, so it is returned as a string.
"""
function report(reg::ReggressionSession, eid::Integer; ci::Bool = false,
                data = nothing, test_data = nothing, loss = nothing)
    train = something(data, reg.dataset)
    test = something(test_data,
                     isempty(reg.test_data) ? "-" : reg.test_data)
    lossstr = something(loss, loss_arg(reg))
    cistr = ci ? " with ci" : ""
    return run_raw(reg,
        "report $(_db_spec(reg)) $(reg.dataset_name) $train $test $eid$cistr $lossstr")
end

"""
    normalize_expression(expr) -> String

Normalise a printed expression for display/comparison: remove whitespace and
relabel parameters `tN` in order of first appearance to `t0, t1, ...`.

For cross-database fitness joins use the native `Key` column from
[`all_expressions`](@ref) / [`fitness_lookup`](@ref) instead: it also sorts and
flattens commutative `Add`/`Mul` operands, which this string helper cannot do.
"""
function normalize_expression(expr::AbstractString)
    s = replace(strip(expr), r"\s+" => "")
    mapping = Dict{Int,Int}()
    out = IOBuffer()
    pos = 1
    for m in eachmatch(r"t(\d+)", s)
        if m.offset > pos
            write(out, s[pos:m.offset-1])
        end
        k = parse(Int, m.captures[1])
        v = get!(mapping, k) do
            length(mapping)
        end
        write(out, "t", v)
        pos = m.offset + length(m.match)
    end
    pos <= lastindex(s) && write(out, s[pos:end])
    return String(take!(out))
end

"""
    fitness_lookup(fitted; n=1_000_000) -> Dict{String,Float64}

Build a canonical-key → fitness lookup from an independently built fitted
e-graph DB. The keys are the same `Key` values returned by
[`all_expressions`](@ref), so you can join an eqsat DB to a fitted DB even when
their e-class ids and commutative operand orders differ:

```julia
exprs  = all_expressions(eq_reg)
lookup = fitness_lookup(fitted_reg)
for row in eachrow(exprs)
    fit = get(lookup, row.Key, missing)
end
```

The native `Key` relabels parameters and sorts/flattens `Add`/`Mul` operands.
It is still a structural key: equality saturation does not guarantee a unique
normal form, so semantically equal but structurally different expressions can
miss. If you control both DBs, merging them with `db_insert!` + `set_fit!` is
the most robust option.
"""
function fitness_lookup(fitted::ReggressionSession; n::Integer = 1_000_000)
    df = run_query(fitted,
        "fitted-expressions $(_db_spec(fitted)) $(fitted.dataset_name) $n")
    lookup = Dict{String,Float64}()
    isempty(df) && return lookup
    for row in eachrow(df)
        ismissing(row.Fitness) && continue
        lookup[string(row.Key)] = Float64(row.Fitness)
    end
    return lookup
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
