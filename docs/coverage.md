# Function coverage report (schema version 1)

`goosetest test` writes a function-level coverage report by default. The report is
a compact JSON document at `coverage/goose.json`, relative to the project root,
with one trailing newline. It describes the current run only: previous reports are
never inputs, and no line, branch, or history data is recorded.

```sh
goosetest test --project .
# Coverage: 2/3 functions (66.66%) -> coverage/goose.json
```

The summary line prints the covered count, the denominator, the truncated
percentage with two decimals, and the report path. Relative paths resolve from
the project; missing parent directories are created.

## Command-line contract

| Option | Behavior |
| --- | --- |
| *(default)* | Collect coverage and write `coverage/goose.json`. |
| `--coverage-output PATH` | Write the report at `PATH` instead. Relative paths resolve from the project. |
| `--no-coverage` | Disable collection, provider calls, and report writing. An existing report is left byte-identical. |
| `--coverage-strict` | Turn coverage errors (unsupported provider, provider failure, render/write failure, no data) into status 2. Without it they warn and the test status is preserved. |

`--no-coverage` conflicts with either other coverage option. All three options
require the `test` command. Coverage is observational: assertion failures keep
status 1 and still write partial data.

`SOURCE_DATE_EPOCH` fixes `generated_at`. It accepts plain decimal Unix seconds
with no sign and no leading zeros, at most `253402300799`; any other value,
including set-but-empty, is a usage error with status 2 before a build. Without
it, `generated_at` is the wall clock, so two runs differ only in that field.

Instrumented builds use a distinct compiler cache partition:
`<workspace>/goose_home/<target-or-default>/<profile>-coverage`. Toggling
coverage therefore rebuilds rather than reusing uninstrumented objects. Coverage
artifacts stay under
`<workspace>/coverage/<target-or-default>/<profile>/`, where `<workspace>` is
`<base>/<sha256(realpath(project))>/` under `$XDG_CACHE_HOME/goosetest`,
`$GOOSETEST_CACHE`, or `--cache-root`. The report path is
independent of those artifacts, and `/coverage/` at any project depth is
git-ignored. The generated `.goosetest_runner.goose` is excluded from the
compiled-file denominator, and generated `gt_*` helper symbols are filtered from
the mapping, so only authored code is counted.

## Providers and accuracy

| Compiler | Backend | Accuracy | Notes |
| --- | --- | --- | --- |
| clang / Apple clang | `llvm` | `exact` | LLVM profile instrumentation plus an `_Exit` flush shim. |
| GNU gcc | `gcov` | `exact` for debug, `approximate` for `-O2` | Requires gcov JSON format version 2. Optimized reports include functions retained by gcov. |
| Apple clang through a `gcc` alias | `llvm` | `exact` | Classification uses `<compiler> --version`, not the executable name. |
| Anything else | `unknown` | — | The target is recorded as failed; the run warns, or returns 2 with `--coverage-strict`. |

The top-level `accuracy` is the single provider accuracy when all targets agree
and `mixed` when they differ. Zero-hit functions are retained.

## Scope and denominator

The denominator is the union of Goose source files actually compiled into the
selected targets. The runner follows project-local imports, including relative and
transitive imports, and also reads source paths from generated C runtime checks. The source
declaration index supplies qualified names and declaration lines. Tests,
generated wrappers, `test_support`, the standard library, dependencies, system
headers, and native C are excluded. Every record is a real Goose declaration.

A C symbol may map to at most one Goose declaration. Ambiguous or unknown symbols
are omitted with a deterministic warning; they are never attached to a guessed
function.

## Lifecycle semantics

- One report per run. Per-target results merge into a union; overlapping functions
  sum their hits. Unselected targets do not appear.
- `incomplete` is true when any selected target is incomplete, failed, or
  cancelled, when fail-fast left a selected target unrun, or when no provider data
  was produced.
- A crash, deadline, or cancellation writes the partial data collected so far and
  marks the affected target `incomplete` with a deterministic error. Cancellation
  still preserves status `128+signal`; strict mode never turns a signal into 2.
- A run with no provider data writes a zero-function incomplete document instead
  of leaving an older successful report. A run that ends before the target loop
  writes the `run_incomplete` variant; no target identity at all produces
  `no_provider_data`.
- `--no-coverage` never writes or removes a report. A concurrent run that loses
  the project lock leaves the active run's report untouched.
- `filtered` is true when `--filter` or a non-`all` `--suite` is active; `filter`
  records the literal filter and `suite` the selected suite. `fail_fast` records
  `--fail-fast`.
- Coverage failures warn by default and preserve the test status. `targets[].status`
  describes coverage state, independently of the CLI's execution summary.

## Schema

Top level:

| Field | Type | Meaning |
| --- | --- | --- |
| `schema_version` | integer | Always `1`. |
| `tool` | string | Always `goosetest`. |
| `generated_at` | integer | Unix seconds, from `SOURCE_DATE_EPOCH` or the wall clock. |
| `project` | string | Absolute project path. |
| `profile` | string | `debug` or `optimized`. |
| `suite` | string | Selected suite (`all` by default). |
| `filtered` | boolean | Whether a filter or non-all suite was selected. |
| `filter` | string | Literal filter text, or `""`. |
| `fail_fast` | boolean | Whether fail-fast was requested. |
| `incomplete` | boolean | Whether the coverage run is partial (see above). |
| `accuracy` | string | `exact`, `approximate`, or `mixed`. |
| `warnings` | array | Deterministic warning records. |
| `summary` | object | Union summary. |
| `targets` | array | Per-target coverage records, sorted by `name`. |
| `files` | array | Union file records, sorted by `path`. |

`summary` has `functions` (denominator), `covered` (functions with `hits > 0`),
`hits` (sum of function hits), and `percent` (a JSON number truncated to two
decimals). File and target summaries use the same shape.

`files[]`:

| Field | Type | Meaning |
| --- | --- | --- |
| `path` | string | Project-relative Goose source path, sorted bytewise. |
| `summary` | object | Summary over this file's functions. |
| `functions` | array | Function records, sorted by qualified name then declaration line. |

`functions[]`:

| Field | Type | Meaning |
| --- | --- | --- |
| `qualified_name` | string | Goose qualified name (`namespace::name`, or `main` for the root). |
| `line` | integer | Declaration line, 1-based. |
| `hits` | integer | Non-negative execution count. |
| `covered` | boolean | Exactly `hits > 0`. |

`targets[]`:

| Field | Type | Meaning |
| --- | --- | --- |
| `name` | string | Target name, or `default`. |
| `profile` | string | `debug` or `optimized`. |
| `compiler` | string | Detected C compiler path, or `""` when detection never ran. |
| `backend` | string | `llvm`, `gcov`, or `unknown`. |
| `accuracy` | string | `exact`, `approximate`, or `mixed`. |
| `status` | string | `complete`, `incomplete`, `failed`, or `not_run`. |
| `error` | string | Empty for `complete`; a deterministic cause otherwise. |
| `files` | array | This target's file records. |
| `summary` | object | Summary over this target's functions. |

`warnings[]` records have `code`, `target` (empty for run-level warnings), and a
deterministic bounded `message`. Report-level codes include `ambiguous_function`,
`no_provider_data`, and `run_incomplete`. Provider mapping diagnostics (for
example `coverage_symbol_conflict`) and report-stage write warnings are printed
to stderr for the operator and are not serialized into this array.

## Example

```json
{
  "schema_version": 1,
  "tool": "goosetest",
  "generated_at": 1795837326,
  "project": "/work/example",
  "profile": "debug",
  "suite": "all",
  "filtered": false,
  "filter": "",
  "fail_fast": false,
  "incomplete": false,
  "accuracy": "exact",
  "warnings": [],
  "summary": {"functions": 2, "covered": 1, "hits": 1, "percent": 50.00},
  "targets": [{
    "name": "default",
    "profile": "debug",
    "compiler": "/usr/bin/clang",
    "backend": "llvm",
    "accuracy": "exact",
    "status": "complete",
    "error": "",
    "files": [{
      "path": "src/sample.goose",
      "summary": {"functions": 2, "covered": 1, "hits": 1, "percent": 50.00},
      "functions": [
        {"qualified_name": "sample::called", "line": 2, "hits": 1, "covered": true},
        {"qualified_name": "sample::uncalled", "line": 3, "hits": 0, "covered": false}
      ]
    }],
    "summary": {"functions": 2, "covered": 1, "hits": 1, "percent": 50.00}
  }],
  "files": [{
    "path": "src/sample.goose",
    "summary": {"functions": 2, "covered": 1, "hits": 1, "percent": 50.00},
    "functions": [
      {"qualified_name": "sample::called", "line": 2, "hits": 1, "covered": true},
      {"qualified_name": "sample::uncalled", "line": 3, "hits": 0, "covered": false}
    ]
  }]
}
```

The real file is rendered on one line with keys in the order shown. Fields may be
added in later schema versions, but version 1 meanings do not change. There is no
LCOV, Cobertura, HTML, history, or trend output.

## Verification

`integration/fixtures/coverage/verify.rb` independently parses the real report and
checks schema, summary arithmetic, sorting, paths, function flags, and target
details. It covers default, `--coverage-output`, `--no-coverage`, and
`--coverage-strict`; `integration/coverage_test.goose` invokes it through the
project's own test run.

```sh
# Unit suite and all integration oracles (macOS or Linux)
task test

# Compiler-specific fixtures
ruby integration/fixtures/coverage/clang/verify.rb ./build/goosetest
SDKROOT="$(xcrun --show-sdk-path)" GOOSE_CC="$(command -v gcc-16)" \
  ruby integration/fixtures/coverage/gcc/verify.rb ./build/goosetest

# Self-host: the repository's own suite with coverage enabled
./build/goosetest test --project .
test -s coverage/goose.json
```

The clang fixture passes on macOS and Linux. The gcc fixture needs a real GNU gcc
and prints `SKIP` with status 0 when none is available. On macOS, install GNU gcc
separately and select it through `GOOSE_CC`; `/usr/bin/gcc` is Apple clang. The
gcc fixture also uses `SDKROOT` to find macOS system headers.
