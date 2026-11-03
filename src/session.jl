# A reggression session: dataset/metadata + the SQLite e-graph/fit paths.

const LOSSES = (:MSE, :LOG10, :Gaussian, :Bernoulli, :Poisson, :MAE, :MAPE,
                :LeastSquares, :Pinball)

"""
    ReggressionSession(dataset; kwargs...)

Open a query session over a reggression SQLite e-graph.

# Arguments
- `dataset`: training CSV (must have a header row). Used for variable names and
  as the default data file for profile/prediction queries.

# Keyword arguments
- `test_data=""`: optional test CSV.
- `loss=:MSE`: one of `:MSE`, `:LOG10`, `:Gaussian`, `:Bernoulli`, `:Poisson`,
  `:MAE`, `:MAPE`, `:LeastSquares`, `:Pinball`.
- `pinball_tau=0.5`: quantile for `:Pinball`.
- `load_from=""`, `parse_csv=""`: accepted for Python API compatibility; the
  DB-native command path ignores them.
- `parse_params=true`, `refit=false`, `simple_output=false`: compatibility flags.
- `dataset_name=""`: dataset key in the DB (defaults to the CSV filename stem).
- `db=""`: SQLite e-graph DB. If empty, a temporary DB is created and removed
  when the session is closed.
- `fit_db=""`: optional separate fit DB (split-DB mode).
"""
mutable struct ReggressionSession
    dataset::String
    test_data::String
    loss::Symbol
    pinball_tau::Float64
    load_from::String
    parse_csv::String
    parse_params::Bool
    refit::Bool
    simple_output::Bool
    dataset_name::String
    db::String
    fit_db::String
    varnames::Vector{String}
    owns_db::Bool
    owned_dir::Union{Nothing,String}
end

function _read_header(dataset::AbstractString)
    try
        f = CSV.File(dataset; limit = 0)
        return String.(f.names)
    catch
        # Minimal fallback for unusual CSV headers; the datasets used by the
        # tutorials are simple comma-separated names.
        header = first(eachline(dataset))
        return String.(strip.(split(header, ',')))
    end
end

function ReggressionSession(dataset::AbstractString;
                            test_data::AbstractString = "",
                            loss = :MSE,
                            load_from::AbstractString = "",
                            parse_csv::AbstractString = "",
                            parse_params::Bool = true,
                            refit::Bool = false,
                            simple_output::Bool = false,
                            dataset_name::AbstractString = "",
                            db::AbstractString = "",
                            fit_db::AbstractString = "",
                            pinball_tau::Real = 0.5)
    dataset = String(dataset)
    isfile(dataset) || throw(ArgumentError("dataset does not exist: $dataset"))

    loss = Symbol(loss)
    loss in LOSSES || throw(ArgumentError(
        "loss must be one of $(join(string.(LOSSES), ", "))"))
    if loss === :Pinball
        0 < pinball_tau < 1 || throw(ArgumentError(
            "pinball_tau must be between 0 and 1"))
    end

    dname = isempty(dataset_name) ? splitext(basename(dataset))[1] :
        String(dataset_name)
    varnames = _read_header(dataset)

    owned_dir = nothing
    db = String(db)
    if isempty(db)
        owned_dir = mktempdir()
        db = joinpath(owned_dir, "reggression.db")
    end

    reg = ReggressionSession(dataset, String(test_data), loss,
                             Float64(pinball_tau), String(load_from),
                             String(parse_csv), parse_params, refit,
                             simple_output, dname, db, String(fit_db),
                             varnames, owned_dir !== nothing, owned_dir)
    finalizer(_close_session, reg)
    return reg
end

function _close_session(reg::ReggressionSession)
    if reg.owned_dir !== nothing
        rm(reg.owned_dir; recursive = true, force = true)
        reg.owned_dir = nothing
    end
    return nothing
end

Base.close(reg::ReggressionSession) = _close_session(reg)

function Base.show(io::IO, reg::ReggressionSession)
    print(io, "ReggressionSession(", repr(reg.dataset), ", dataset_name=",
          repr(reg.dataset_name), ", loss=", reg.loss, ", db=", repr(reg.db))
    isempty(reg.fit_db) || print(io, ", fit_db=", repr(reg.fit_db))
    print(io, ")")
end

loss_arg(reg::ReggressionSession) =
    reg.loss === :Pinball ? "Pinball $(reg.pinball_tau)" : String(reg.loss)

_db_spec(reg::ReggressionSession) =
    isempty(reg.fit_db) ? reg.db : "$(reg.db):$(reg.fit_db)"

set_simple_output!(reg::ReggressionSession, b::Bool) =
    (reg.simple_output = b; reg)

function set_varnames!(reg::ReggressionSession, names)
    reg.varnames = String.(names)
    return reg
end
