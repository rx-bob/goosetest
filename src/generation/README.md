# Single-file runner generation

`generation::generate(output, manifest, audit, spec, options, fail_fast)` consumes
a completed nonempty manifest, the successful mirror audit, a `RootSpec`, the
shared selection options, and the CLI `--fail-fast` flag. It appends one
deterministic Goose source to a caller-owned buffer. It does not write files, run a
compiler, inspect production entries, or copy package declarations from any
authored root.

Only `generation::status(output) == 0` permits a caller to stage the result. A
failed generation leaves `output.complete` false and reports the first cause with a
useful source path; partial output is never executable input. Staging and cleanup
of the project directory belong to the CLI; see
[ephemeral staging](ARTIFACTS.md).

## Zero-root inputs

`RootSpec` carries everything an authored root module used to declare:

| Field | Meaning |
| --- | --- |
| `packages` | `PackageImport { name, source }` declarations, already merged from `main.goose` and `goosetest.json`. |
| `goosetest_source` | Explicit source for the `goosetest` package, or empty for a bare `import goosetest;`. |
| `setup`, `teardown` | `EntryHook { import_path, namespace_name, fn_name }`, or an empty hook. |
| `completion_path` | Out-of-tree completion record under the workspace cache. |
| `fail_fast` | Seeds `results.fail_fast` in the generated runner. |

The generator always declares `goosetest`, inserts it in lexical position among
the other package imports, and emits an explicit `from "<source>"` clause only when
`goosetest_source` is set. It never infers packages from imports; discovery
harvests them and the CLI merges `targets[].packages` over top-level `packages`
over `main.goose`.

## Emitted source

The preamble is fixed and deterministic:

1. Line 1 is the sentinel `// goosetest:ephemeral-v1` (the staging ownership
   contract).
2. `import os;` and `import std;`.
3. Sorted `import <pkg> from "<source>";` declarations, including `goosetest`.
4. The setup import, then the teardown import when it names a different module.
5. Deduplicated, lexically sorted test module imports (`import test.foo_test;`).

The same `Manifest` and `RootSpec` always produce byte-identical output, and two
cases in one suite contribute a single module import.

Each discovered case becomes one global helper, `fn gt_case_<idx>(t:
goosetest::Test&)`, so generated C functions stay small for `clang -O2` and each
frame stays bounded. There are no function registries or escaping closures. Each
helper calls `<ns>::<fn>` through `goosetest::execute_case` or
`goosetest::execute_fixture` and keeps the runtime recovery boundary in its static
call ancestry, so a hard assertion stops its case and returns to the runner.
Original path, namespace, function, display bytes, and declaration line populate
`CaseIdentity` through small `gt_source_<idx>_path`, `_namespace`, `_function`,
`_display`, and `_reason` accessors; the runtime copies them before execution.
Fixture-using cases keep separate setup, body, and cleanup recovery phases, and a
failed setup suppresses the body while cleanup is still attempted.

Suite hooks are emitted inline as `gt_suite_<sidx>_before(t) -> bool` and
`gt_suite_<sidx>_after(t)` with `gt_suite_<sidx>_path`/`_namespace` accessors.
Setup failure produces explicit case skips and cleanup still runs. Disabled cases
retain a typechecked cold wrapper behind `if false` and only record skips at
runtime; filtered cases take an unselected cold path and increment the filtered
count. Suite readiness is computed from selected, non-disabled cases, so a suite
with no executable cases runs no hooks. Fail-fast marks later selected executable
cases as not run while preserving current-suite cleanup.

`gt_run_all()` allocates the result arenas with the full manifest case count and a
metadata capacity computed from emitted identities and hook/skip records, applies
`fail_fast`, invokes each `gt_case_<idx>` in manifest order, calls
`reporting::report(results, selected)`, and returns
`gt_finish_completion(goosetest::run_status(results), "<completion path>")`.
`gt_finish_completion` writes `<status>\n` to that path only when the process was
invoked with exactly `--goosetest-completion`, and reports status 2 if the record
cannot be written.

`main()` calls the optional setup hook, runs `gt_run_all()`, calls the optional
teardown hook, and calls `exit(status)`. A setup hook returning `false` invokes the
teardown hook and exits 2; a teardown hook returning `false` exits 2.

## Bounds and source encoding

| Bound | Value |
| --- | ---: |
| `max_source_bytes` | 67108864 bytes for the whole runner |
| Namespace, function and import segment | 48 bytes |
| Original test module path including extension | 100 bytes |
| Display label or disabled reason | 1024 decoded bytes |
| Encoded literal chunk | at most 64 source bytes |

`max_source_bytes` is injectable and nonnegative; the exact limit succeeds and one
byte more fails deterministically with no finished output. Discovery's own
suite/case/input limits apply independently. Identifier, path, and metadata bounds
make emitted style guarantees explicit; valid but longer source names receive an
actionable generation error rather than truncated identifiers. Test namespaces
prefixed with `gt_` are rejected because generated helpers own that prefix, and the
retired `goosetest_generated` prefix stays reserved.

The dedicated literal encoder escapes quotes, backslashes, controls and non-ASCII
bytes. Short append statements reconstruct exact original bytes inside metadata
helpers, including NUL and UTF-8. This keeps long encoded labels out of both
120-column lines and long wrapper functions. Generation never runs a formatter.

## Verification

```sh
goose build --debug main.goose -o /tmp/goosetest
/tmp/goosetest test --project . --filter test/generation/
goose build --debug test_support/oracles/generation_test.goose -o /tmp/goosetest-generate
ruby integration/fixtures/generation/verify.rb /tmp/goosetest-generate
goosefmt check --config .goosefmt.toml src/generation test/generation \
    test_support/generation.goose \
    test_support/oracles/generation_test.goose examples/basic
```

Expected: the generated unit suite and generation compile checks both exit 0.
Ruby is the independent temporary parent/process launcher; it builds through
zero-root fixtures in paths containing spaces and another cwd. It checks local
native-package and `build` sidecar paths, escaped and maximum-size labels, exact
output determinism, unsupported inputs and exact/over budgets, original-source
failure attribution, and 350 exact ordered case visits inside one runner file.
Emitted source passes goosefmt and explicit line/function/column checks before
compilation, without a formatting pass. Disposable consumers and compiler caches
are cleaned even if an assertion fails.

`examples/basic` is a zero-root consumer: it keeps no `goosetest_root.goose` and
no checked-in generated tree, and runs through the same generate, compile, unlink,
and execute loop as any other project. Its `goosetest` package resolves through the
runtime resolver, or through an explicit declaration when the example is copied
outside the repository. The independent `bootstrap_root.goose` harness and
`test_support/bootstrap.goose` remain the original explicit runtime oracle.

Selection options apply to stable IDs through the shared discovery selector.
Generation still emits every case: excluded cases keep their normal call graph
behind an unreachable branch and increment only the filtered count at runtime.
Empty selections are rejected before generation.
