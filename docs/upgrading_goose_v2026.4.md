# Goose v2026.4 migration record

The project now targets Goose v2026.4. The compiler release notes are at
<https://github.com/aardappel/goose/releases/tag/v2026.4>.

## Compiler and platform

- Platform: Linux x86_64, kernel `6.12.0-160000.35-default`.
- Compiler: `goose v2026.4` (runtime `dce889723a23`), SHA-256
  `3d584165b790da8aab9169936b9c97262f0be6537866825f02e12169fad9251c`.
- Native toolchain: GCC 15.3.0, Clang 19.1.7, Ruby 3.4.10, Task 3.54.0.
- The v2026.3 comparison compiler was the official Linux x64 release
  (`goose runtime 4d3da949e563`), SHA-256
  `b56c1cf28f020a89ae164ee53c086d8ffff04f285331115ce448e1d4244eca24`.

## Migration findings

- Updated the documented compiler requirement and build instructions to v2026.4.
- Rewrote every live foreign declaration to v2026.4's
  `extern fn name(signature) = "native_symbol";` syntax. Each native symbol name
  and signature remains unchanged. Rebuilding the CLI and native test binaries
  emitted no deprecated-extern warnings.
- Removed two redundant integer casts flagged by v2026.4. The project does not
  parse compiler success text or use the changed stack/BCE analysis output.
- Audited package imports and native sidecars. The importable assertion package
  has no native sidecar; CLI and test executables explicitly own their C sources.
  No duplicated package C source or link declaration needed removal, and no
  `c_headers` sidecar is required.
- No standard-library helper, namespace, JSON import, dynamic extern, or new
  formatter dependency required a source change. `goosefmt` remains the project
  style checker; `goose format` was not adopted.
- Changed Task's directory bootstrap from `goose run` to a debug native build
  followed by execution. On this host, TinyCC in-process execution failed under
  both versions (`library 'c' not found` in v2026.3 and `mprotect failed` in
  v2026.4). The compiler's native build path works. This is recorded as a host
  limitation; the CLI's supported build and run workflow is verified.
- Made the existing native integration fixtures portable to Linux: the process
  tree fixture now declares its POSIX types, and the target fixture checks Linux
  process state through `/proc` while retaining its macOS `sysctl` path. Added a
  `dup` before changing the encoding of an empty Ruby log string, which Ruby
  3.4.10 returns frozen.
- Corrected the package regression's negative fixture formatting so its documented
  `goosefmt` check succeeds after materializing the `.goose.data` input.

The parse/typecheck/optimization summary is no longer printed on successful
compiles unless `--stats` is requested. Build and runner paths rely on exit
status and the produced executable; tests passed without expecting those lines.

## Verification

Using the exact v2026.4 compiler above:

- `task build` — passed; built and launched `build/goosetest`.
- `task test` — passed; 4 independent build oracles and all 16 self-host,
  failure-contract, process, and consumer matrices passed.
- `task example` — passed; all 4 basic consumer cases passed.
- `task check` — passed; 209 repository cases and 4 basic consumer cases passed,
  configured-target checks passed, and 372 Goose files passed style checks.
- Profile integration checks built and ran both debug (`-O0`) and optimized
  (`-O2`) targets. Native process, filesystem, staging, and external consumer
  fixtures were included in the verifier.
- An isolated package consumer outside the checkout built and ran from both its
  own directory and an unrelated directory. Both passing runs returned 0; both
  intentionally failing runs returned exactly 1. `goosefmt` checks passed for
  the passing and failing consumer copies.
- The same full standalone v2026.3 verifier passed before migrating the Goose
  source declarations. This established a working baseline after correcting
  environment-only Ruby and Linux C fixture issues.
- `git diff --check` passed.

The v2026.4 full suite is verified on Linux x86_64. macOS v2026.4 and Windows
were not tested as part of this migration; the historical macOS v2026.3 check is
not a substitute for testing the new compiler there.
