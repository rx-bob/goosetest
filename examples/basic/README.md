# Basic package consumer

This example imports the actual goosetest package. Its default tests all pass.
Use the pinned Goose v2026.5 compiler; no native sidecar or
third-party runtime library is required.

From the repository root:

```sh
task build
build/goosetest test --project examples/basic
```

Expected output and process status:

```text
goosetest results (locations identify test declarations)
PASS integration/arithmetic_test.goose::arithmetic_test::test_round_trip (integration/arithmetic_test.goose:21)
PASS test/calculator_test.goose::calculator_test::test_addition (test/calculator_test.goose:8)
PASS test/calculator_test.goose::calculator_test::test_subtraction (test/calculator_test.goose:12)
PASS test/calculator_test.goose::calculator_test::test_zero_identity (test/calculator_test.goose:16)
Cases: 4 passed, 0 failed, 0 skipped, 0 errors, 0 not run; 0 filtered
Assertions: 8; suite-hook errors: 0
```

The executable exits 0. Build output comes from the compiler, separately from
the example's output above.

## Layout and package wiring

- `src/calculator.goose` contains production arithmetic.
- `test/calculator_test.goose` mirrors that module with ordinary namespaced
  `test_*(t: goosetest::Test&)` functions and direct imports.
- `integration/arithmetic_test.goose` spans addition and subtraction, with a fresh
  `Fixture` and `before_each`/`after_each` hooks for every case.
- `bootstrap_root.goose` and `test_support/bootstrap.goose` retain the independent
  explicit harness used by the original package regression.
- There is no authored root module and no checked-in generated tree. The CLI
  generates `.goosetest_runner.goose` for the build, unlinks it, and runs the
  binary from the out-of-tree workspace cache.

`bootstrap_root.goose` declares `import goosetest from "../..";`, which resolves
relative to that file, not the shell's working directory. In a separate project
beside a goosetest checkout, use `"../goosetest"`; subordinate files keep
`import goosetest;`. `goosetest test` needs no such declaration at all: it resolves
the runtime package from the project, `GOOSETEST_RUNTIME`, an installed
`<prefix>/share/goosetest`, or the checkout that contains the CLI. Do not copy the
runtime into your application or reconstruct its package modules.

Adding or changing tests needs no root or registration-list edit: the CLI
regenerates from the complete audited manifest on every run. See the
[CLI instructions](../../src/CLI.md) for execution, `--keep-generated`, and the
cache layout.

Per-case fixtures and before_each/after_each hooks are supported alongside
fixture-free tests; see [lifecycle contracts](../../src/runtime/LIFECYCLE.md).
Suite hooks and compiler-checked disabled cases are supported.


## Assertions and failure behavior

Equality is **expected first**: `t.assert_eq(42, calculator::add(20, 22))`.
`assert_ne` takes the unexpected value first. Assertion messages are optional
except for `fail(message)`. Hard assertions record diagnostics, stop the current
case, and permit later cases to run. `check_eq` records a failure and continues
unless a storage budget is exhausted.

Goose builtin `assert`, `abort`, and runtime checks are fatal checks, not
recoverable test assertions. Use framework assertions for ordinary expectations.
The generated runner returns 1 for assertion failures and 2 for incomplete/resource-error
runs; it does not convert a fatal runtime abort into a normal case result.

The [runtime reference](../../integration/fixtures/runtime/README.md) explains
owned result storage, limits, diagnostics, and status codes. The reusable console renderer prints finalized records; assertions themselves
do not print. Fatal aborts are reported as runner errors (status 2) by the CLI.

## External verification

The [package regression procedure](../../integration/fixtures/package/README.md)
copies this project outside the repository and verifies it from two working
directories. Its deliberately failing replacement suite is stored as `.goose.data`
and materialized only in that disposable copy. The default example is never edited
to introduce an intentional failure.

Check example style from the repository root:

```sh
goosefmt check --config .goosefmt.toml examples/basic
```

Without Task, build the CLI directly and run:

```sh
goose build --debug main.goose -o /tmp/goosetest
/tmp/goosetest test --project examples/basic
```

Repeated runs reuse the out-of-tree compiler cache and rebuild the executable.
Generated source exists only for the duration of `goose build`, so the checkout
stays clean and no ownership metadata is stored in the project.
