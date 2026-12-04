<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo_dark_bg.svg">
    <img src="assets/logo_light_bg.svg" alt="goosetest" width="320">
  </picture>
</p>

## What is goosetest?

`goosetest` is an assertion library and test runner for [Goose](https://aardappel.github.io/goose/) (`v2026.5`). No manual test registration lists or macros—just write ordinary `test_*` functions and let `goosetest` discover, generate, and run them:

- **Zero-boilerplate discovery** for mirrored unit tests (`test/`) and integration suites (`integration/`).
- **Rich assertions & lifecycle hooks** (`assert_eq`, `check_eq`, per-case `Fixture`, `before_each` / `after_each`).

## Installation

Requires [Goose v2026.5](https://aardappel.github.io/goose/), `clang`, and [Task](https://taskfile.dev/).

```sh
git clone https://github.com/rx-bob/goosetest.git
cd goosetest
task install
```

Installs the `goosetest` CLI into `~/.local/bin` (override the prefix with `GOOSETEST_INSTALL_PREFIX=/your/prefix task install`).

## Configuration

No root module is needed. `goosetest` writes one sentinel-guarded
`.goosetest_runner.goose` immediately before compiling, removes it before the tests
run, and keeps every persistent artifact (compiler caches, test binary, completion
record, coverage scratch) in an out-of-tree cache under `$XDG_CACHE_HOME/goosetest`
(or `$GOOSETEST_CACHE`, or `--cache-root`). No generated file survives a run;
`--keep-generated` is the only way to retain the generated source.

By default, `goosetest` discovers unit tests in `test/` (mirroring `src/`) and
integration tests in `integration/`. Package declarations come from
`main.goose`:

```goose
import goosetest from "../goosetest";
import helper from "../helper";
```

The `goosetest` package itself also resolves from `$GOOSETEST_RUNTIME`, from
`<prefix>/share/goosetest` beside an installed CLI, or from a development checkout
ancestor, so a consumer project can declare nothing at all. To keep tests in
custom directories, define named targets, or pin native sources and run hooks, add
a `goosetest.json`:

```json
{
  "version": 1,
  "targets": [{
    "name": "core",
    "tests": [{"path": "tests/request", "kind": "unit"}],
    "build": "core.build",
    "setup": "test_support.setup::prepare",
    "teardown": "test_support.setup::cleanup",
    "mirror": {"policy": "off", "pairs": []}
  }]
}
```

Top-level and per-target `packages` map package names to sources and override
`main.goose`; `targets[].entry` no longer exists and is rejected as an unknown
field. Earlier versions also required an authored root module and left a checked-in
generated directory in the project; both are gone, and an existing project should
delete them rather than keep them in sync.

## Usage

Write ordinary `test_*` functions taking `t: goosetest::Test&` (and an optional `Fixture&`):

```goose
namespace calculator_test;

import goosetest;
import src.calculator;

fn test_addition(t: goosetest::Test&) {
    t.assert_eq(42, calculator::add(20, 22));
}
```

Run your suites with the CLI:

```sh
# Discover, build, and run all tests
goosetest test --project .

# List discovered test cases or filter by substring / suite
goosetest list --project .
goosetest test --project . --filter test_addition --fail-fast

# Run a configured target in debug or optimized mode
goosetest test --project . --target core --profile debug --offline
goosetest test --project . --target core --profile optimized --offline
```

## Coverage

Every `goosetest test` run collects function coverage and writes
`coverage/goose.json`. A summary line follows the target summary:

```text
Coverage: 2/3 functions (66.66%) -> coverage/goose.json
```

```sh
# Write somewhere else
goosetest test --project . --coverage-output build/coverage.json

# Skip collection and leave an existing report untouched
goosetest test --project . --no-coverage

# Make coverage errors fatal (CI gates); default mode warns and keeps test status
goosetest test --project . --coverage-strict
```

The report is schema version 1, function-level, and current-run only. Clang uses
LLVM profiles; GNU gcc uses gcov (approximate under `-O2`); unsupported compilers
warn and skip. Coverage builds use a separate compiler cache partition, so
toggling coverage may rebuild. `/coverage/` is git-ignored. See
[docs/coverage.md](docs/coverage.md) for the full schema, lifecycle, provider
support, and verification commands.

