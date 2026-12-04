# Architecture and operational limits

The CLI separates read-only discovery from generation, ephemeral staging,
compilation, and execution. The assertion runtime can be imported without the
CLI's native filesystem or process adapters.

## Execution flow

1. `src/config/` loads the bounded project config, if present. Legacy projects
   inventory `src/`, `test/`, and optional `integration/`; configured projects
   inventory only roots belonging to selected targets, applying exclusions before
   visiting entries. Strict targets audit declared unit pairs; off targets do not
   scan production roots. All inventories use explicit entry, path, source, and
   recursion budgets and reject symlinks in visited roots.
2. The lexer and declaration parser recognize real source structure, comments,
   strings, signatures, and supported metadata. Stable case IDs combine relative
   source path, namespace, and function name. Display labels do not affect IDs.
3. `src/discovery/project_imports.goose` harvests the zero-root inputs with that
   same lexer: top-level `import <pkg> from "<source>";` declarations from
   `<project>/main.goose`, and the presence of an adjacent `main.build`. Comments,
   string literals, and ordinary module imports are ignored. Configured
   `packages` entries override harvested declarations. `runtime_locator.goose`
   then resolves the `goosetest` package itself, so no authored root has to
   declare it.
4. `src/generation/` emits one deterministic runner source from the complete
   audited manifest and a `RootSpec`. Selection changes execution, not compile
   validation: disabled and filtered tests retain cold call paths with valid
   assertion recovery ancestry. Nothing is written by this stage; a single
   in-memory buffer is either complete or rejected as a whole.
5. Only while `goose build` runs, the CLI atomically writes
   `<project>/.goosetest_runner.goose` (and `<project>/.goosetest_runner.build`
   when a target `build` file or `main.build` applies), both stamped with the
   sentinel line. Compiler caches, the compiled binary, the completion record, and
   coverage scratch all live in the out-of-tree workspace cache for the project.
6. The CLI invokes the configured compiler as `build --debug` (or `-O2` for the
   optimized profile) on the ephemeral runner, then unlinks the ephemeral files
   before the test binary starts. Each selected target has its own cache
   partition, completion record, and child process; unselected targets are not
   compiled. Previous binary and completion records are removed before
   compilation. Failed builds never leave an executable to run.
7. Generated wrappers call the runtime through case and phase recovery
   boundaries. The console reporter consumes finalized records; the generated
   `main()` propagates status and runs configured setup/teardown hooks.
8. Coverage is default-on for `test`. The compiler runs through the CLI's own
   wrapper mode, which forwards to the real C compiler with LLVM profile or gcov
   instrumentation and links an `_Exit` flush shim (Goose exits through `_Exit`,
   bypassing `atexit`). Instrumented builds use the `<profile>-coverage` cache
   partition. After each target, provider output is parsed with bounded streaming
   scanners and mapped to Goose declarations using the runner's local import graph
   and the generated C file references. One union report is rendered once and published atomically
   after the target loop; per-target reports are never written. `--no-coverage`
   adds no wrapper, no `--cc`, and invokes no provider tool. See
   [coverage](coverage.md).

## Project root versus workspace cache

The project directory holds authored sources only. Relative package and native
paths in `main.goose`, `main.build`, and `goosetest.json` resolve from the same
root as the ephemeral runner, so they stay valid unchanged.

| Location | Contents |
| --- | --- |
| `<project>/.goosetest_runner.goose` | Generated runner source; exists only during `goose build`, unless `--keep-generated` is passed. |
| `<project>/.goosetest_runner.build` | Mirrored native build declarations; same lifetime as the runner source. |
| `<workspace>/lock` | Exclusive workspace lock, one per project. |
| `<workspace>/goose_home/<target>/<profile>[-coverage]/` | Compiler `GOOSE_HOME` for the target and profile. |
| `<workspace>/<target>/tests` | Compiled test binary. |
| `<workspace>/<target>/completion` | Completion record written after reporting. |
| `<workspace>/coverage/<target>/<profile>/` | Per-target coverage scratch. |

`<workspace>` is `<base>/<sha256(realpath(project))>/`, where `<base>` resolves in
strict order: `--cache-root`, `GOOSETEST_CACHE`, `$XDG_CACHE_HOME/goosetest`, and
`$HOME/.cache/goosetest`. Relative or empty bases are rejected rather than
rebased. The 64-byte lowercase hex project key is derived from the canonical path,
so relative and symbolic-link spellings of one checkout share one cache while two
distinct checkouts never share a lock or a compiler cache. Cache directories are
created `0700` and opened without following symlinks.

One nonblocking exclusive `flock` on `<workspace>/lock` covers the whole target
loop, so consecutive targets reuse the same deterministic ephemeral filenames
without collision and a second concurrent run on the same project fails with
status 2 instead of interleaving builds.

## Sentinel ownership and cleanup

Every ephemeral file starts with the exact line `// goosetest:ephemeral-v1`
followed by a newline. Before replacing or unlinking anything at those two names,
the staging layer inspects the existing entry with `O_NOFOLLOW` and `fstat` and
requires a regular file, a single link, and the exact sentinel prefix. A user
file, directory, symlink, or hardlink at either name is never modified or
removed; the run fails with an actionable error instead.

Writes go to `.goosetest_runner.tmp` with `O_WRONLY | O_CREAT | O_EXCL |
O_NOFOLLOW` and mode `0600`, are flushed, and are renamed atomically onto the
target name. A leftover sentinel-owned temporary file from an earlier crash is
reclaimed on entry. The files are unlinked as soon as `goose build` returns, on
success, compiler error, or timeout, so a failed or passing run leaves no
generated source in the tree. `--keep-generated` retains both files instead and
prints the preserved runner path to stderr for inspection.

`SIGINT` and `SIGTERM` handlers unlink the active ephemeral files with
async-signal-safe calls, restore the previous dispositions, and re-raise, so the
conventional interruption status still reaches the shell. A `SIGKILL` cannot be
caught; the sentinel ownership check makes the next run reclaim those stale files
safely.

## Runtime ownership and failures

`goosetest::Test` borrows caller-owned result tables and diagnostic/metadata arenas.
Case identities are copied into retained metadata before execution. Recorded
failures retain their phase and owned diagnostic text until reporting completes.
The reporter escapes terminal control bytes and identifies declaration locations.

Hard assertions use `return from goosetest::run_case`; generic global bridges
provide the public `t.assert_*` vocabulary. This compiler requires a matching
recovery ancestor even for code paths that would pass. Cold generated references
preserve it for disabled and filtered functions. Ordinary fatal Goose assertions
and native crashes have no equivalent recovery boundary.

Fixture construction is local to each fixture-using case. Setup, body, and cleanup
have separate recoverable phases; failed setup suppresses the body while cleanup
is still attempted. Suite hooks have their own failure records. Fail-fast is
observed after cleanup, preserving earlier failures. Exhausted storage marks the
run incomplete rather than dropping records and reporting success. See
[lifecycle](../src/runtime/LIFECYCLE.md) and [runtime storage](../integration/fixtures/runtime/README.md).

Configured `setup` and `teardown` hooks wrap the whole target run inside the
generated `main()`. A failed setup calls the teardown hook and exits 2; a failed
teardown also exits 2. Hooks are ordinary project functions, not framework
callbacks; they are not run after a target is terminated by a deadline,
cancellation, or fatal process error.

## Finite defaults

All sizes below are bytes unless stated otherwise. Discovery and generation
limits are fixed in the CLI; they are not configuration flags.

| Boundary | Default bounds |
| --- | --- |
| Filesystem inventory | 65,536 entries; depth 64; 4,096 bytes/path; 8,388,608 retained path bytes; 1,048,576 bytes/file; 67,108,864 source bytes total. |
| Syntax manifest | 1,048,576 bytes/file; 67,108,864 total bytes; 262,144 tokens/file; nesting 128; 4,096 suites; 65,536 cases; 8,388,608 text bytes. |
| Generated runner | One source buffer of 67,108,864 bytes (`max_source_bytes`); identifiers 48 bytes; test module paths 100 bytes; display labels and disabled reasons at most 1,024 decoded bytes each. |
| Zero-root inputs | 1,048,576 bytes for `main.goose` and for `main.build`; 64 package declarations; 65,536 bytes of retained harvested text. |
| Workspace cache | Base and every derived path at most 4,095 bytes; project key 64 hex bytes. |
| Runtime API defaults | 4,096 cases; 16,384 failure records; 1,048,576 diagnostic bytes; 1,048,576 metadata bytes. |
| CLI stage deadlines | Compilation 120 seconds; execution 120 seconds; termination grace 1 second. |
| Process adapter | 256 arguments; packed argv at most 65,536 bytes; cwd at most 4,096 bytes; deadline 1–86,400,000 ms; grace 0–60,000 ms. |
| Selection text | Literal filter at most 4,096 bytes. |
| Coverage model | 65,536 files; 65,536 functions; 4,096 name bytes; 1,024 warnings; 8,388,608 report bytes. |
| Provider parsing | Streaming 65,536-byte chunks; 64 MiB export/paired-object cap; 1,000,000 symbols; 8,388,608 name-storage bytes; 1,024 warnings. |
| gcov export | 256 pairs; 64 MiB per paired object; 4,096 object files; 600-second aggregate deadline. |

Generated runners set case capacity from the full discovered manifest and compute
metadata capacity from emitted identities and hook/skip records. They retain the
runtime failure and diagnostic limits. Those generated capacities differ from the
standalone runtime API's defaults. A budget breach exits 2 with a diagnostic;
it is not a truncated successful run.

Compiler/run deadlines accept CLI overrides of 1–86,400 seconds. They include
process launch and wait, but cannot promise hard real-time cleanup under kernel
or scheduler stalls. The native adapter owns a process group, escalates graceful
termination, and reaps its direct child. Descendants that detach or change
credentials are outside that group guarantee. This is not per-case process
isolation or a security sandbox. See [process contract](../src/platform/PROCESS.md).

## Self-hosting

This repository is an ordinary zero-root project. Its root `goosetest.json`
declares one strict target; the native adapters and the self-host scratch hooks
that an authored root module used to declare now live in that configuration:

```json
{
  "version": 1,
  "targets": [{
    "name": "selfhost",
    "tests": [
      {"path": "test", "kind": "unit"},
      {"path": "integration", "kind": "integration"}
    ],
    "mirror": {"policy": "strict", "pairs": [{"source": "src", "tests": "test"}]},
    "build": "goosetest_root.build",
    "setup": "test_support.selfhost::prepare",
    "teardown": "test_support.selfhost::cleanup"
  }]
}
```

`goosetest_root.build` lists the native sources for the CLI-target build;
`test_support/selfhost.goose` owns preparation and cleanup of the repository's
scratch and fixture state. `examples/basic` uses the same zero-root layout with no
configuration file at all. Neither project keeps a checked-in generated directory
or an authored root module. The removed multi-file staging layer existed only to
publish, own, and prune that directory; the single-file emitter and the two
sentinel-guarded ephemeral files replace it, so there is no ownership metadata and
nothing to prune.

## Verification boundaries

The repository runs its own mirrored units and independent integration suites
through the same ephemeral runner as any consumer; `goosetest.json` supplies the
native `build` file and the self-host `setup`/`teardown` hooks. Supporting modules
and standalone oracles live outside scanned roots in `test_support/`; invalid
source is inert fixture data.

A separate Ruby parent compares lexical source inventory, CLI listing, and
actual PASS rows, then injects failures into disposable copies and checks exact
statuses and diagnostics. Independent matrices cover legacy and configured
discovery, both profiles, target/native isolation, sentinel protection,
`--keep-generated`, out-of-tree caches, zero-root onboarding, lifecycle, process
cancellation, finite boundaries, and coverage (clang, GNU gcc where available,
and the independent JSON contract verifier). Silly and Promptnook adoption fixtures use
recorded source snapshots; they do not mutate or require those application
checkouts. Parent-owned temporary directories and bounded process waits keep
verification artifacts separate from authored source. See the
[external verification matrix](../integration/fixtures/README.md).

The [goosefmt consumer](adopting_goosefmt.md) demonstrates a public package
boundary. [Silly adoption](adopting_silly.md) keeps URL/HTTP suites in subsystem
paths with an optional native target. [Promptnook adoption](adopting_promptnook.md)
separates deterministic domain cases from a disposable native target. These
fixtures prove framework boundaries, not full consumer migrations or database
parity.
