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
- `db_insert!(reg, expr; alg, relab=true)` → `InsertResult(eid, existed)`
  (`relab=false` preserves parameter indices: `t<N>` is exactly `Param N`,
  repeated `tN` labels stay shared and printed forms round-trip)
- `isnew(result)`
- `set_fit!(reg; eid, fitness)`
- `ruleset_arg(spec)` → normalise a ruleset spec (builtin name, `@FILE`, rule
  string, or vector of rules)
- `eqsat(reg; iterations, ruleset)` → `String`
- `eqsat_frontier(reg; iterations, ruleset)`
- `canonical_eid(reg, eid)`
- `all_expressions(reg; limit)` → `Id, Expression, Size, Key`
- `get_nexpressions(reg, eid; n, permutations, as_div, as_sqr, maxlen)`
- `report(reg, eid; ci, data, test_data, loss)`
- `fitness_lookup(fitted; n)` → `Dict{String,Float64}` keyed by `Key`
- `normalize_expression(expr)`
- `persist!(reg; fname, fit_db)`
- `run_raw(reg, query)` / `run_query(reg, query; dataframe)`
- `native_version()` / `version()`
- `set_simple_output!`, `set_varnames!`

### Custom rulesets

`eqsat` and `eqsat_frontier` accept any ruleset spec: a builtin name
(`"default"`, `"params"`, `"simple"`, `"constant"`, `"basic"`, `"fun"`,
`"merge-only"`), a rules file, inline rules, or a vector of rules:

```julia
eqsat(egg; iterations = 5, ruleset = "merge-only")
eqsat(egg; iterations = 5, ruleset = "x + 0 -> x; log(exp(x)) <=> x")
eqsat(egg; iterations = 5, ruleset = ["x + 0 -> x", "x / x -> 1 | isNotZero(x)"])
eqsat(egg; iterations = 5, ruleset = "@my_rules.txt")   # one rule per line
```

Rules are `lhs -> rhs` (one-way) or `lhs <=> rhs` (bidirectional), optionally
with conditions on the matched wildcards (`"x / x -> 1 | isNotZero(x)"`).
Patterns use `x<i>` for feature *i*, `t<i>` for parameter *i*, single letters
(or `v<i>`) as wildcards, and `...` for the remaining factors of a product (or
summands of a sum). Known conditions: `isConst`, `isConstPos`, `isNotParam`,
`isNotZero`, `isEven`, `isInteger`, `isPositive`, `isValid`.

### Joining an independently built fitted DB

`Key` is a commutative/associative canonical key produced by the native
`canonical-expressions` command: parameters are relabelled and `Add`/`Mul`
operands are flattened/sorted. It is stable across independent e-graphs, so:

```julia
exprs  = all_expressions(eq_reg)          # Id, Expression, Size, Key
lookup = fitness_lookup(fitted_reg)        # Key => Fitness

for row in eachrow(exprs)
    fit = get(lookup, row.Key, missing)
end
```

This is still a structural key; equality saturation does not guarantee a
unique normal form, so some semantically equal but structurally different
expressions can miss. If you control both DBs, merging them with
`db_insert!` + `set_fit!` is the most robust option.

## Examples

[`examples/top_insert.jl`](examples/top_insert.jl) demonstrates duplicate
detection, fitting one expression, and querying it back:

```bash
julia --project=. examples/top_insert.jl
```

[`examples/eqsat_fitted_join.jl`](examples/eqsat_fitted_join.jl) demonstrates
the full loop: insert/duplicate check, frontier eqsat, canonical expression
enumeration, and joining to an independently built fitted DB via the canonical
`Key` column:

```bash
julia --project=. examples/eqsat_fitted_join.jl
```

[`examples/integration_workflow.jl`](examples/integration_workflow.jl) is the
complete integration example: batched candidate generation, duplicate skipping,
frontier eqsat per batch, canonical eids, canonical expression enumeration, and
a fitness join against an independently built fitted DB:

```bash
julia --project=. examples/integration_workflow.jl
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
