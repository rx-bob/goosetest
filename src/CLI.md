# CLI discovery and execution

Build with the pinned Goose v2026.4 compiler, from the repository root:

```sh
goose build --debug main.goose -o /tmp/goosetest
/tmp/goosetest list --project examples/basic
/tmp/goosetest check-mirror --project examples/basic
/tmp/goosetest --help
```

`main.build` links the filesystem, process, staging, and coverage adapters. The
importable assertion package still has no native sidecar. The compiler is needed
to build this executable; list and check-mirror do not invoke it when inspecting a
project.

`--project PATH` defaults to `.` and may precede the command. Paths containing
spaces are supported. Use `./` for paths beginning with `--`. Repeated options,
extra commands/positionals, missing or empty project values, and unknown options
fail with status 2 and usage text. `--help` alone or alongside valid arguments
returns 0 without opening the project. Invalid arguments still fail with help
present. Execution and selection options are described below.

Before discovery, the CLI reads only `<project>/goosetest.json`. A missing file
keeps legacy `src`/`test`/`integration` discovery. Existing files must be valid
version 1 JSON with unique object keys, known fields, bounded target/root/pair/package
lists, valid target names and lexical project-relative paths. Malformed config
exits 2; it never falls back to legacy behavior. A valid config selects its
explicit test roots and exclusions. Test roots admit only `*_test.goose` files;
helper `.goose` files and `.goose.data` sidecars are ignored. Exclusions match
exact project-relative files or slash-terminated directory prefixes and are
applied before opening files or descending. Excluded entries count as inspected
entries, but excluded contents do not consume source bytes. Missing configured
roots fail validation.

Targets with `mirror.policy: "strict"` audit each declared source/tests pair
using paths relative to those roots. Targets with `mirror.policy: "off"` do not
scan source roots and skip mirror enforcement; they still parse admitted test
suites and reject malformed suites. `check-mirror` reports that enforcement is
disabled and exits 2 when no target enables strict mirroring. Mirror counts are
file correspondence, not source coverage claims.

All commands use the same complete [project validation](discovery/MIRRORS.md):
filesystem scan, bidirectional unit audit, integration admission and declaration
validation. A layout failure reports all missing/orphaned/bad-name records before
syntax parsing. Syntax failures retain their path, line and column. Empty suites
and projects fail. No partial listing appears on failure.

Successful output goes to stdout; failures and usage diagnostics go to stderr.
Status 0 means a valid list/audit/help request. Status 2 means invalid usage,
layout, read, discovery or resource failure. Status 1 reports executed assertion failures. Failure output explicitly says discovery is incomplete.

## Zero-root projects

No authored root module is needed. A project with `src/`, `test/`, and optional
`integration/` runs `goosetest test` with no configuration at all, and a project
with other roots needs only `goosetest.json`.

The CLI derives everything an authored root used to declare:

| Input | Source |
| --- | --- |
| Package declarations | `packages` in `goosetest.json` (top-level, then target-level override), falling back to top-level `import <pkg> from "<source>";` declarations harvested from `main.goose`. |
| Native build declarations | Target `build` file, else an adjacent `main.build` mirror. |
| Runtime package | `goosetest` package declaration, else `GOOSETEST_RUNTIME`, else `<exe_dir>/../share/goosetest`, else the nearest development checkout ancestor. |
| Run hooks | Target `setup` and `teardown` (`"module.path::fn"`). |
| Completion record | Always out of tree, under the workspace cache. |

`main.goose` is read for package declarations only; it is never compiled by
`goosetest`. Commented-out or quoted imports cannot register a package, and a
missing `main.goose` is an ordinary library project with zero harvested packages.
More than 64 declarations, a conflicting duplicate name, or a source that is not
a valid identifier fails with status 2 and a declaration location.

The runtime package resolves in one strict order:

1. A `goosetest` package declared in `goosetest.json` or harvested from `main.goose`.
2. `GOOSETEST_RUNTIME`.
3. `<exe_dir>/../share/goosetest`, installed beside the CLI.
4. The nearest ancestor of the executable or of the resolved `--project` directory
   that holds both `goosetest.goose` and `src/runtime/execution.goose`, which is a
   development checkout.

The first two are pins: an unusable pin fails instead of silently selecting another
installation. Each candidate must expose `goosetest.goose` as a regular file, and a
missing runtime reports every checked location. `scripts/install.goose` copies
`goosetest.goose`, `src/runtime/*`, and `src/reporting/*` into
`<prefix>/share/goosetest/`, so an installed CLI is self-contained.

## Configured projects

Place one version 1 `goosetest.json` at the project root whenever roots, targets,
or native sources are not the defaults. This minimal form keeps a test root at its
existing path and disables source mirror checks:

```json
{
  "version": 1,
  "targets": [{
    "name": "core",
    "tests": [{"path": "tests/request", "kind": "unit"}],
    "mirror": {"policy": "off", "pairs": []}
  }]
}
```

A `core` test ID starts with `core::`; source modules do not need to move under
`src/`. `targets[].entry` is retired and rejected as an unknown field, together
with every other unknown top-level or target field.

Optional `packages`, `build`, `setup`, and `teardown` fields complete the
zero-root layout:

```json
{
  "version": 1,
  "packages": {"helper": "../helper"},
  "targets": [{
    "name": "core",
    "tests": [{"path": "tests/request", "kind": "unit"}],
    "packages": {"support": "../support"},
    "build": "core.build",
    "setup": "test_support.setup::prepare",
    "teardown": "test_support.setup::cleanup",
    "mirror": {"policy": "off", "pairs": []}
  }]
}
```

`packages` is an object mapping a Goose package name to its source path, at most
64 entries per object. A target-level entry overrides a top-level entry with the
same name, and both override a harvested `main.goose` declaration. `build` is a
project-relative `.build` file; `setup` and `teardown` are
`<dot.separated.modules>::<function>` hooks called by the generated `main()`.
Absolute paths, `.`/`..` segments, backslashes, non-identifier names, and
malformed hooks fail config loading with a field diagnostic and status 2.

For strict unit correspondence, configure one exact pair per unit root:

```json
{
  "version": 1,
  "targets": [{
    "name": "core",
    "tests": [{"path": "tests/request", "kind": "unit"}],
    "mirror": {
      "policy": "strict",
      "pairs": [{"source": "src/request", "tests": "tests/request"}]
    }
  }]
}
```

Strict pairs compare relative module stems; test roots must be unit roots. Every
unit root needs one pair. Integration roots do not have pairs. `check-mirror`
reports disabled enforcement and exits 2 for an `off` target; it never presents
an empty correspondence list as coverage.

Use distinct targets when native dependencies differ. Only the selected target's
`build` file is mirrored into the ephemeral runner, so a pure-Goose target never
links another target's native sources:

```json
{
  "version": 1,
  "targets": [
    {"name": "core",
     "tests": [{"path": "tests/core", "kind": "unit"}],
     "mirror": {"policy": "off", "pairs": []}},
    {"name": "database",
     "tests": [{"path": "tests/database", "kind": "integration"}],
     "build": "database.build",
     "mirror": {"policy": "off", "pairs": []}}
  ]
}
```

```text
# core.build
c_sources = ["native/core.c"];
```

```text
# database.build
c_sources = ["db/adapter.c"];
```

Selecting `core` excludes the database root, its build file, and its native
objects from discovery and compilation. Dependencies imported by a selected
package still belong to that target's build; place helpers deliberately when their
imports are optional.

```sh
goosetest list --project . --target core
goosetest test --project . --target core --profile debug --offline
goosetest test --project . --target core --profile optimized --offline
goosetest test --project . --target all --fail-fast
```

`--target NAME` is repeatable; omission and `--target all` select every target
in bytewise name order, and `all` cannot be combined with a name. A filter never
narrows syntax or type checking inside a selected target. A selected target with
matching cases builds the full target; a target with no matches is skipped when
another selected target has matches. If the entire selection matches zero cases,
the command exits 2. See [discovery roots](discovery/README.md),
[mirror policy](discovery/MIRRORS.md), and
[ephemeral staging](generation/ARTIFACTS.md).

## Ephemeral runner and workspace cache

`goosetest test` writes one generated file per target, compiles it, removes it,
and then runs the resulting binary. The loop for a target is:

1. Resolve the workspace cache and hold its exclusive lock for the whole target
   loop.
2. Generate the runner source in memory and reject it unless the complete buffer
   is valid.
3. Remove the previous `<workspace>/<target>/tests` and
   `<workspace>/<target>/completion`, so an older success can never supply new
   evidence.
4. Atomically write `<project>/.goosetest_runner.goose`, plus
   `<project>/.goosetest_runner.build` when a target `build` file or `main.build`
   applies.
5. Run `goose build` with `GOOSE_HOME=<workspace>/goose_home/<target>/<profile>[-coverage]`
   and `-o <workspace>/<target>/tests`.
6. Unlink both ephemeral files as soon as the compiler returns, on success, compile
   error, or timeout.
7. Execute `<workspace>/<target>/tests --goosetest-completion` in the project
   directory and require the exact `<status>\n` record in
   `<workspace>/<target>/completion`.

Both ephemeral files start with the exact line `// goosetest:ephemeral-v1`. That
sentinel is the ownership contract: a pre-existing file without it, a directory, a
symlink, or a hardlink at either name is never overwritten or unlinked, and the run
fails with status 2 and the offending path. Writes use a temporary
`.goosetest_runner.tmp` created with `O_EXCL | O_NOFOLLOW`, then an atomic rename; a
sentinel-owned temporary file left by an earlier crash is reclaimed. `SIGINT` and
`SIGTERM` unlink the active ephemeral files before re-raising, so an interrupted
build leaves a clean tree. A `SIGKILL` cannot be caught; the next run reclaims those
stale sentinel files instead of failing.

`--keep-generated` is test-only and may occur once. It keeps
`.goosetest_runner.goose` (and `.goosetest_runner.build`, if used) after the build
and prints the retained runner path to stderr. Without it, nothing generated is
left in the project after the run.

`--cache-root PATH` overrides the cache base; it is also test-only. Relative
paths are rejected. Precedence is `--cache-root`, then `GOOSETEST_CACHE`, then
`$XDG_CACHE_HOME/goosetest`, then `$HOME/.cache/goosetest`. Under the base the CLI
uses one directory per canonical project path:

```text
<base>/<sha256(realpath(project))>/
  lock
  goose_home/<target>/<debug|optimized>[-coverage]/
  <target>/tests
  <target>/completion
  coverage/<target>/<debug|optimized>/
```

`<target>` is the configured target name, or `default` for a project without
`goosetest.json`. Cache directories are created with mode `0700` and opened
without following symlinks; derived paths are capped at 4095 bytes. The compiler
child receives the target/profile `GOOSE_HOME`, while the caller and the test
binary keep their inherited environment. Instrumented and plain objects never
share a partition, so toggling coverage may rebuild; separate projects sharing one
cache base stay independent because the project hash separates them. Each
invocation still rebuilds its binary.

A nonblocking exclusive lock on `<workspace>/lock` covers generation, compilation,
execution, and child cleanup for every selected target of one run. A second
concurrent `goosetest test` on the same project reports the contention, exits 2, and
leaves the active run's coverage report untouched. Closing the descriptor or
process death releases the lock without stale lockfiles.

Configuration, discovery, mirror, syntax, selection, runtime-resolution, and
target `build` validation all happen before step 4. Any of those failures exits 2
with zero `.goosetest_runner.*` files created and no other project mutation.

## Output contract

Listing follows sorted relative paths and declaration order. Each case includes
unit/integration kind, stable `<path>::<namespace>::<function>` identity and
`path:line:column`. Recognized display names and disabled reasons appear on
indented following lines. Backslashes are doubled; control bytes are escaped as
`\xNN` so decoded metadata cannot create fake rows. Case IDs never depend on labels.
The summary counts all discovered, executable and disabled cases; listing does
not execute them. Configured case IDs start with `<target>::`; legacy IDs remain
`<path>::<namespace>::<function>`. A disabled-only project remains valid.

`check-mirror` prints each successful correspondence and matched/missing/orphaned
counts, bad-filename count and independent integration-suite count. These measure
file correspondence, not statement, branch or behavioral coverage. `list` and
`check-mirror` are deterministic, write no project artifacts, and never invoke the
compiler.

The help text lists finite filesystem and syntax defaults. For accounting details,
see [inventory limits](discovery/README.md) and [syntax limits](discovery/SYNTAX.md).
The CLI additionally caps the explicit project argument at 4096 bytes. Reports are
rendered one record at a time rather than accumulating another whole-project arena.

## Reproducible checks

The process matrix uses Ruby only as the temporary parent/process launcher,
with an independent Goose oracle that uses builtin assertions,
independent of framework assertions. Run as an unprivileged user for permission
fixtures. Choose build/cache paths outside the inspected project:

```sh
export GOOSE_HOME=/tmp/goosetest-cli-cache
goose build --debug main.goose -o /tmp/goosetest
/tmp/goosetest test --project . --suite unit
goose build --debug test_support/oracles/cli_test.goose -o /tmp/goosetest-cli-oracle
ruby integration/fixtures/cli/verify.rb /tmp/goosetest /tmp/goosetest-cli-oracle
goosefmt check --config .goosefmt.toml main.goose src/arguments.goose src/cli.goose \
    src/cli_output.goose test/arguments_test.goose test/cli_test.goose \
    test_support/oracles/cli_test.goose
```

Expected: the generated unit suite and CLI process checks both exit 0. Checks
cover exact listing/audit bytes, control metadata, argument ownership/errors,
actual child statuses, repeated/default-cwd/explicit-project output, the basic
example, rename diagnostics, malformed/empty suites, helper filenames, empty or
missing roots, unreadable files and file budgets. Project snapshots compare
entries, types, modes, sizes, content hashes and modification times (not access
times). Invalid production code and enabled write-sentinel bodies remain untouched;
the parent always removes its disposable fixtures after success or failure.

## One-command execution

`goosetest test --project PATH` validates the selected inventory, generates one
runner source in memory, stages it as `.goosetest_runner.goose`, builds it with
`goose build --debug`, unlinks the staged file, and executes the binary from the
workspace cache. Both child stages use the project directory. Legacy projects keep
unqualified case IDs; configured projects select targets with repeatable
`--target NAME`, and omission or `--target all` runs all targets in bytewise
order. Only selected roots are scanned, and all selected targets pass discovery
and syntax preflight before generation or compilation. Configured IDs include the
target, such as `core::tests/core/path_test.goose::path_test::test_decode`.

A valid selected target with no filter matches is reported as selection-excluded
and is not compiled when another selected target has matches; a selection with no
matches anywhere exits 2. `--suite` classifies configured roots as unit or
integration independently of mirror policy. Compiler and test stdout/stderr are
inherited.

Multi-target runs print a target/profile header before each target and a sorted
target summary at the end. The summary distinguishes passed, assertion failure,
incomplete, all-disabled, selection-excluded, and not-run targets. Without
`--fail-fast`, an assertion failure does not prevent later targets from running;
a compiler or runtime failure continues only when its child was reaped and cleanup
succeeded. `--fail-fast` stops after the first nonzero target result and marks
remaining selected targets `NOT RUN`. Cancellation stops immediately and returns
130 or 143. Aggregate status preserves the interruption status first, then status
2, then status 1, otherwise 0.

`--compiler PATH` defaults to `goose` through PATH. `test --profile debug|optimized`
defaults to `debug`; debug passes `-O0 --debug`, while optimized passes `-O2`
without debug checks. `--offline` passes Goose's offline flag and is opt-in.
Compiler arguments are passed literally without a shell. An explicit relative path
containing `/` is relative to the project directory; use an absolute path when
invoking from elsewhere. `--compile-timeout-seconds N` and
`--run-timeout-seconds N` each default to 120, accept integers 1..86400, and use
one second termination grace. These flags require `test`. With `--offline`, a cold
cache missing a dependency fails with status 2 and never reuses an older test
binary.

Coverage is on by default for `test`. `--coverage-output PATH` overrides the
default `coverage/goose.json`; relative paths resolve from the project, missing
parents are created, and the report is published atomically. `--no-coverage`
disables collection and report writing and conflicts with either other coverage
option. `--coverage-strict` turns coverage failures into status 2; without it,
coverage failures warn and preserve the test status. All three flags require
`test`. `SOURCE_DATE_EPOCH` fixes the report's `generated_at` so identical inputs
render byte-identical JSON: decimal Unix seconds with no sign and no leading
zeros, at most 253402300799 (the range the C compiler itself accepts). Any other
value, including a variable that is set but empty, is a usage error with status 2
before any build, so a typo never fails inside the compiler. Without the variable
`generated_at` is the wall clock, so two default runs differ only in that field;
reproducible bytes require the fixed value.

Per-target coverage scratch lives under
`<workspace>/coverage/<target>/<profile>/`, object files stay under
`<workspace>`, and the coverage plan instruments the binary at
`<workspace>/<target>/tests`. Only the current target's directory is cleaned
before its build. `.goosetest_runner.goose` is excluded from the compiled
production file denominator, and generated `gt_case_`, `gt_suite_`, `gt_run_all`,
`gt_finish_completion`, and `gt_source_` symbols are filtered out of the mapping,
so the report counts authored code only.

A selected target that ends incomplete or cancelled records a failed coverage
target with a deterministic stage error even when it failed before collection
started, so the report's `incomplete` flag and target list stay consistent with
the CLI summary. The record's error
names the deterministic stage that failed (test generation, ephemeral staging,
stale output removal, compiler cache path, compiler cache creation, or the
coverage plan's own diagnostic); the compiler and backend are recorded only when
the coverage plan actually detected them. A `test` run that ends before the target
loop (configuration, target resolution, discovery or mirror errors, generation,
runtime resolution, zero-match selection, a lock setup or staging defect other than
contention, or a usage error after the `test` command) replaces a previous report
with the incomplete zero-function document and one `run_incomplete` warning; a
run that produces no
provider record at all (no target identity available) writes the `no_provider_data`
variant instead. A usage error raised before the `test` command is recognized, or
one that leaves the project path malformed (an empty `--project` value), cannot be
attributed to a run and leaves the report untouched. When another
`goosetest` run already holds the project lock, the aborted run warns and leaves
the active run's report alone. `--no-coverage` never writes or removes a report.

The CLI target summary reports execution state (passed, failed, incomplete,
cancelled), while `targets[].status` in the report reports coverage state
(complete, incomplete, failed, not run). The two axes are independent: a run whose
coverage provider is unavailable can pass its tests while the report records its
coverage target as failed, and `incomplete` then describes the coverage run rather
than the test outcome. See [the coverage schema](../docs/coverage.md) for every
field, provider support, accuracy labels, and the independent verification
commands.

Status 0 means completed passing tests, 1 means ordinary assertion failures,
and 2 means usage, validation, generation, staging, compiler, fatal runtime,
process, deadline or incomplete execution. Cancellation preserves 128+signal.
Generated execution writes the completion record after reporting; missing or
mismatched evidence rejects early `exit(0)` and `exit(1)`. This detects accidental
premature termination, not deliberately forged results by project code.

Configured `setup` and `teardown` hooks wrap the run inside the generated
`main()`. A setup hook returning `false` calls the teardown hook and exits 2; a
teardown hook returning `false` exits 2. Hooks are ordinary project functions;
framework hooks are not run after a target is terminated by a deadline,
cancellation, or fatal process error.

Each selected target compiles and runs as its own child process, so native globals
start fresh between targets. Cases within one target share that process and its
state. Put a hazardous suite in its own target when it needs process isolation;
goosetest does not reset state between individual cases or suites. A fatal child
failure may be followed by another target only after its owned process group has
been cleaned up and the direct child reaped; cleanup failure stops the run.
This boundary does not clean detached descendants, external services, or shared
database state. Keep disposable resource setup in configured hooks and do not
point test fixtures at a shared production database.

The project directory is treated as authored input. The only writes are the two
sentinel-guarded ephemeral files, and they are removed before the binary runs.
A failed write, staging refusal, or build never starts the test binary, and the
compiled binary is rebuilt on every invocation rather than reused from a previous
run. `--keep-generated` is the only way to retain generated source, and it prints
the path it kept. Per-case
fixtures and before_each/after_each hooks are supported, as are before_all/after_all
suite hooks; see [lifecycle contracts](runtime/LIFECYCLE.md). Disabled cases
compile without executing and report skips with their reasons. Selection and
fail-fast are described below.

Independent verification:

```sh
goose build --debug main.goose -o /tmp/goosetest
/tmp/goosetest test --project . --filter test/execution/
ruby integration/fixtures/execution/verify.rb /tmp/goosetest
```

The external verifier creates and removes its own projects and checks pass/fail,
next-case continuation, compiler failure, fatal checks, early exits, empty/audit/
generation rejection, stale binary prevention, project-relative resources, missing
compiler/output, compile/run deadlines, and cancellation.

The generated runtime report starts with `goosetest results`, after compiler
output. It includes declaration locations, stable IDs, display names, escaped
phase diagnostics, and finalized-case totals. See [console reporting](reporting/README.md)
for not-run/filtered accounting and the plain ASCII escaping contract.

## Selection and fail-fast

`--filter TEXT` is a literal, case-sensitive substring match against the complete
stable ID (`path::namespace::function`); it is not a regular expression or a display
label match. `--suite unit|integration|all` limits the test-root kind and defaults
to `all`. Both options apply identically to `list` and `test`, after a complete
layout/metadata audit. An empty filter matches all IDs. Filters are owned UTF-8/raw
argument bytes bounded at 4096 bytes; characters such as `*`, `[` and `.` have
no special matching syntax. A value beginning with `--` is still literal filter
text when it follows `--filter`.

```sh
/tmp/goosetest list --project examples/basic --filter '::test_addition'
/tmp/goosetest test --project examples/basic --suite unit --filter calculator
/tmp/goosetest test --project examples/basic --fail-fast
```

An empty selection returns status 2 with `selection matched zero cases`, before
writing the ephemeral runner or compiling. A nonempty disabled-only selection
compiles and returns status 0 with skips and no hook/fixture side effects. Explicit
selection listing reports selected executable/disabled counts and excluded count.
Display labels never affect matching. `check-mirror` rejects selector flags and
always audits the whole project; `--fail-fast` is accepted only by `test`.

Execution always compiles every discovered test, including tests excluded by
kind or filter. Excluded code and its relevant fixture/hook references remain
in typechecked unreachable paths. Selection cannot hide missing mirrors,
malformed metadata, unsupported syntax, or compiler errors. Excluded cases add
to the filtered count and do not become skipped or consume case records.

`--fail-fast` stops later executable case bodies after an ordinary case or suite
hook failure. Current-case cleanup finishes first; current-suite cleanup still
runs once, including after failed suite setup. A cleanup failure itself can
trigger the stop. Future suites run no hooks. Later selected executable cases
receive `NOT RUN` with reason `fail-fast`, distinct from filtered exclusions,
explicit disabled skips, and current-suite `suite setup failed` skips. Disabled
selected cases retain their skip reason even after a stop. Status remains 1;
resource/process errors still return 2. Without the flag, ordinary failures do
not prevent later cases or suites from running.

The independent process matrix is
`ruby integration/fixtures/selection/verify.rb /tmp/goosetest`.
