# Reggression.jl

Julia wrapper for [`reggression`](https://github.com/folivetti/reggression),
built on the Python-free `libreggression_capi` C ABI.

This is the M1 milestone: session setup, raw command access, `top`, `db_insert!`,
`set_fit!`, `persist!`, and version reporting.

## Requirements

- Julia 1.10+
- A built `libreggression_capi` shared library from the sibling
  `reggression` checkout:

  ```bash
  cd ../reggression
  cabal build reggression:foreign-library:reggression_capi
  ```

  The package searches `../reggression/dist-newstyle/build` automatically, or
  set `REGRESSION_LIB` / call `Reggression.set_library!`.

## Quick start

```julia
using Reggression, DataFrames

egg = ReggressionSession("train.csv"; loss = :MSE, db = "egraph.db")

# Build from scratch (DB-native, no fitting on insert):
res = db_insert!(egg, "t0 * x0")
res.eid       # root e-class id
res.existed   # false the first time, true if the expression was already there
set_fit!(egg; eid = res.eid, fitness = 0.9)
top(egg, 10)

# Query an existing DB:
egg = ReggressionSession("train.csv"; db = "egraph.db",
                         dataset_name = "my_dataset")
top(egg, 10; filters = ["size < 10"], criteria = :fitness)
```

Set `REGRESSION_LIB` before the first call if the library is not found:

```bash
REGRESSION_LIB=/path/to/libreggression_capi.so julia --project -e 'using Reggression; ...'
```

## M1 API

- `ReggressionSession(dataset; ...)`
- `top(reg, n; filters, criteria, pattern, root, negate, ci, data)`
- `db_insert!(reg, expr; alg)` → `InsertResult(eid, existed)`
- `isnew(result)`
- `set_fit!(reg; eid, fitness)`
- `persist!(reg; fname, fit_db)`
- `run_raw(reg, query)` / `run_query(reg, query; dataframe)`
- `native_version()` / `version()`
- `set_simple_output!`, `set_varnames!`

## Examples

[`examples/top_insert.jl`](examples/top_insert.jl) demonstrates duplicate
detection, fitting one expression, and querying it back:

```bash
julia --project=. examples/top_insert.jl
```

## Tests

```bash
cd ../reggression
SO=$(cabal list-bin reggression:foreign-library:reggression_capi)
cd ../Reggression.jl
REGRESSION_LIB="$SO" julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()'
```

## Notes

- `db_insert!` never fits/evaluates. It uses the native `insert-check`
  command: the returned `existed` flag means the expression's root e-class was
  already structurally present in the graph (e.g. `t0 * x0` and `(t0 * x0)`
  report the same e-class and `existed=true` on the second call).
- The session's `db` file **is** the persisted e-graph; `persist!` makes a
  file-level snapshot (main DB + WAL/SHM) for compatibility with the Python
  API. The legacy Haskell `persist` command writes an in-memory graph and is
  not used here.
- GHC hosts one RTS per process; calls are serialised by a global lock. If
  another Julia package embeds a GHC RTS later, both must share one runtime.
- RTS options (`+RTS ... -RTS`) are ignored in shared-library builds; set
  `GHCRTS` before the first call if needed.
