# Low-level binding to the Python-free reggression C ABI
# (`foreign-library reggression_capi` in the Haskell package).

const _rts_lock = ReentrantLock()
const _rts_ready = Ref(false)
const _lib_path = Ref{String}("")
const _lib_handle = Ref{Ptr{Cvoid}}(C_NULL)

"""
    ReggressionError(msg)

Raised when the native reggression library reports an error, either through
the `status` out-parameter of `reggression_run` or a failed query parse.
"""
struct ReggressionError <: Exception
    msg::String
end

Base.showerror(io::IO, e::ReggressionError) = print(io, "reggression: ", e.msg)

"""
    set_library!(path)

Point the wrapper at a `libreggression_capi` shared library. Must be called
before the first query (the GHC RTS is process-global and cannot be re-targeted
once initialised). Returns `path`.
"""
function set_library!(path::AbstractString)
    _rts_ready[] && throw(ArgumentError(
        "cannot change the reggression library after the RTS has been initialised"))
    p = String(path)
    isfile(p) || throw(ArgumentError("library does not exist: $p"))
    _lib_path[] = p
    _lib_handle[] = C_NULL
    return p
end

function _candidate_names()
    Sys.iswindows() ? ["reggression_capi.dll"] :
        ["libreggression_capi." * Libdl.dlext]
end

function _find_library()
    p = get(ENV, "REGRESSION_LIB", "")
    !isempty(p) && return String(p)
    !isempty(_lib_path[]) && return _lib_path[]

    names = _candidate_names()
    candidates = String[]
    for name in names
        push!(candidates, joinpath(@__DIR__, "..", "deps", name))
    end

    # Local development: pick up a sibling `reggression` Cabal build.
    base = normpath(joinpath(@__DIR__, "..", "..", "reggression",
                             "dist-newstyle", "build"))
    if isdir(base)
        for (dir, _, files) in walkdir(base)
            for name in names
                name in files && push!(candidates, joinpath(dir, name))
            end
        end
    end

    matches = unique(filter(isfile, candidates))
    isempty(matches) && throw(ArgumentError(
        "could not find the reggression C ABI library; set REGRESSION_LIB " *
        "or call Reggression.set_library!(\$path)"))
    return matches[argmax(mtime.(matches))]
end

function _library_handle()
    if _lib_handle[] == C_NULL
        path = _find_library()
        _lib_path[] = path
        _lib_handle[] = Libdl.dlopen(path)
    end
    return _lib_handle[]
end

_sym(name::Symbol) = Libdl.dlsym(_library_handle(), name)

function _take_string(ptr::Ptr{UInt8})
    ptr == C_NULL &&
        throw(ReggressionError("native library returned a null pointer"))
    s = unsafe_string(ptr)
    ccall(_sym(:reggression_free), Cvoid, (Ptr{UInt8},), ptr)
    return s
end

"""
    initialize(; lib=nothing, rtsopts=String[])

Initialise the GHC RTS and load the native library. Idempotent and serialised.
Called automatically by every query. `rtsopts` is accepted for forward
compatibility but ignored: GHC's `-rtsopts` has no effect in a shared library;
set `GHCRTS` before the first call to tune the RTS.
"""
function initialize(; lib = nothing, rtsopts = String[])
    lib !== nothing && set_library!(lib)
    lock(_rts_lock) do
        _rts_ready[] && return nothing
        if !isempty(rtsopts)
            @warn "RTS options are ignored in shared-library builds; set GHCRTS before the first call"
        end

        argv = String["reggression"]
        ptrs = Vector{Ptr{UInt8}}(undef, length(argv) + 1)
        GC.@preserve argv ptrs begin
            for (i, a) in enumerate(argv)
                ptrs[i] = Base.unsafe_convert(Cstring, a)
            end
            ptrs[end] = C_NULL
            ret = ccall(_sym(:reggression_init), Cint,
                        (Cint, Ptr{Ptr{UInt8}}), length(argv), ptrs)
            ret == 0 || throw(ReggressionError("reggression_init returned $ret"))
        end

        atexit(_shutdown)
        _rts_ready[] = true
        return nothing
    end
end

function _shutdown()
    lock(_rts_lock) do
        _rts_ready[] || return nothing
        _rts_ready[] = false
        ccall(_sym(:reggression_exit), Cvoid, ())
        return nothing
    end
end

"""
    native_version() -> VersionNumber

Version reported by the native `reggression` library.
"""
function native_version()
    initialize()
    s = _take_string(ccall(_sym(:reggression_version), Ptr{UInt8}, ()))
    return VersionNumber(s)
end

version() = native_version()
