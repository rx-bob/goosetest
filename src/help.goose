// CLI usage and reference help text shared by arguments and error output.
namespace help;

fn text() -> const u8[:] {
    return """
Usage: goosetest <list|check-mirror|test|fuzz> [--project PATH] [--help]
       goosetest --help

list          List selected stable IDs, source locations, kinds and disabled reasons.
test          Discover, generate, compile and execute (including fuzz seed replay).
fuzz          Build and run selected fuzz_* targets with libFuzzer or honggfuzz.
check-mirror  Validate full layout and declarations; report file correspondence.
--project     Project directory; defaults to current directory. May precede command.
--target NAME                 Select a configured target; repeatable. --target all selects all.
--compiler PATH                Test compiler executable; default goose, resolved through PATH.
--profile debug|optimized      Compiler profile for test; default debug.
--cache-root PATH              Test workspace cache base; default GOOSETEST_CACHE or user cache.
--offline                      Test/fuzz only: do not fetch missing compiler dependencies.
The cache base must be absolute; the per-project key is sha256(realpath(project)).
--compile-timeout-seconds N     Compilation deadline; default 120 seconds.
--run-timeout-seconds N         Execution deadline; default 120 seconds.
Timeouts accept integers 1 through 86400; termination grace is 1 second.
--filter TEXT                  Literal stable-ID substring for list/test/fuzz; default empty (all).
--suite unit|integration|fuzz|all  Case kind for list/test; default all.
--fail-fast                    Test/fuzz only: stop further cases after the first failure.
--keep-generated               Test/fuzz only: keep .goosetest_runner.goose after the build.
--coverage-output PATH         Test only: report path; default coverage/goose.json.
--no-coverage                  Test only: disable coverage collection and report writing.
--coverage-strict              Test only: coverage failure exits 2; default warns and preserves status.
--fuzz-engine MODE             Fuzz only: auto (default), libfuzzer (Clang), or honggfuzz (Clang/GCC).
--fuzz-time-seconds N          Fuzz only: max fuzz duration in seconds (1 through 86400).
--fuzz-runs N                  Fuzz only: max fuzz iterations (1 through 1000000000).
--fuzz-cc PATH                 Fuzz only: C compiler or hfuzz-* wrapper (GCC auto-selects honggfuzz).
--fuzz-corpus PATH             Fuzz only: writable corpus directory override.
--fuzz-artifacts PATH          Fuzz only: crash artifact output directory override.
--no-sanitizers                Fuzz only: disable ASan/UBSan instrumentation.
Coverage is on by default for test; failures warn unless --coverage-strict.
Coverage builds use a separate compiler cache partition; toggling --no-coverage may rebuild.
Fuzz builds use a separate compiler cache partition and replay <seeds>/<ns>/<fn> (default testdata/fuzz).
Filter text is at most 4096 bytes; an explicit empty filter matches all IDs.
--help        Show help; other arguments must still be valid. No project is scanned.

Legacy layout requires src/ and test/ mirrors; integration/ and fuzz/ are optional.
Configured projects declare test roots and strict/off mirror policy in goosetest.json.
Each admitted suite needs a test; configured ordinary helpers stay importable but are not discovered.
Put shared helpers in test_support/. No authored root entry is required or audited; the ephemeral runner is never discovered.
Selection never weakens discovery or typechecking within a selected target. list and check-mirror never compile or run tests.
Configured target names are sorted bytewise for output and execution. Unselected target roots and sidecars are not compiled.
Only @DisplayName and @Disabled metadata are supported; disabled cases compile but never execute.

Default finite limits (bytes unless stated):
Filesystem: 65536 entries, depth 64, 4096 per path, 8388608 retained path bytes,
1048576 per file, 67108864 total source bytes. Symlinks under scanned roots are errors.
Syntax: 1048576 per file, 67108864 total, 262144 tokens/file, nesting 128,
4096 suites, 65536 cases, 8388608 retained metadata bytes.
Discovery limits are fixed. goosetest.json is bounded and validated across all configured targets.
Exit: 0 valid list/audit/help or completed passing tests/fuzz; 1 executed assertion or fuzz failure;
2 usage, discovery, generation, compilation, process, deadline or incomplete-run error.
Cancellation preserves conventional interruption status. Mirror counts are not code coverage.
""";
}
