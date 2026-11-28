// Incremental CLI grammar owns every value beyond temporary argv storage.
namespace arguments;

import src.discovery.selection;

enum Command {
    None,
    List,
    CheckMirror,
    Test
}
enum Pending {
    None,
    Project,
    Compiler,
    Profile,
    CacheRoot,
    CoverageOutput,
    CompileTimeout,
    RunTimeout,
    Filter,
    Suite,
    Target
}
enum Profile {
    Debug,
    Optimized
}
struct Options {
    project: u8[>..]&,
    compiler: u8[..4096] = [],
    cache_root: u8[..4096] = [],
    coverage_output: u8[..4096] = [],
    coverage_output_seen: bool = false,
    no_coverage: bool = false,
    no_coverage_seen: bool = false,
    coverage_strict: bool = false,
    coverage_strict_seen: bool = false,
    profile: Profile = Profile.Debug,
    filter: u8[..4096] = [],
    targets: u8[..4096] = [],
    target_count: i64 = 0,
    target_all: bool = false,
    suite: selection::Suite = selection::Suite.All,
    filter_seen: bool = false,
    suite_seen: bool = false,
    fail_fast: bool = false,
    keep_generated: bool = false,
    command: Command = Command.None,
    pending: Pending = Pending.None,
    help: bool = false,
    project_seen: bool = false,
    compiler_seen: bool = false,
    cache_root_seen: bool = false,
    profile_seen: bool = false,
    offline: bool = false,
    compile_timeout_seen: bool = false,
    run_timeout_seen: bool = false,
    compile_timeout_seconds: i64 = 120,
    run_timeout_seconds: i64 = 120,
    error: const u8[:] = "",
}

fn profile_name(profile: Profile) -> const u8[:] {
    if profile == Profile.Optimized {
        return "optimized";
    }
    return "debug";
}

fn selection_options(options: Options&) -> selection::Options {
    return selection::Options {
        filter: options.filter,
        suite: options.suite
    };
}

fn new_options(project: u8[>..]&) -> Options {
    assert(project.len == 0);
    return Options {
        project: project,
        ..
    };
}

fn consume(options: Options&, value: u8[:]) {
    if options.error.len > 0 {
        return;
    }
    if options.pending != Pending.None {
        consume_value(options, value);
        return;
    }
    if value == "list" || value == "check-mirror" || value == "test" {
        consume_command(options, value);
        return;
    }
    consume_option(options, value);
}

fn consume_option(options: Options&, value: u8[:]) {
    if value == "--project" {
        expect_value(options, Pending.Project, options.project_seen);
        options.project_seen = true;
    } else if value == "--compiler" {
        expect_value(options, Pending.Compiler, options.compiler_seen);
        options.compiler_seen = true;
    } else if value == "--profile" {
        expect_value(options, Pending.Profile, options.profile_seen);
        options.profile_seen = true;
    } else if value == "--cache-root" {
        expect_value(options, Pending.CacheRoot, options.cache_root_seen);
        options.cache_root_seen = true;
    } else if value == "--coverage-output" {
        expect_value(options, Pending.CoverageOutput, options.coverage_output_seen);
        options.coverage_output_seen = true;
    } else if value == "--no-coverage" {
        if options.no_coverage_seen {
            options.error = "--no-coverage may occur only once";
        }
        options.no_coverage_seen = true;
        options.no_coverage = true;
    } else if value == "--coverage-strict" {
        if options.coverage_strict_seen {
            options.error = "--coverage-strict may occur only once";
        }
        options.coverage_strict_seen = true;
        options.coverage_strict = true;
    } else if value == "--compile-timeout-seconds" {
        expect_value(options, Pending.CompileTimeout, options.compile_timeout_seen);
        options.compile_timeout_seen = true;
    } else if value == "--run-timeout-seconds" {
        expect_value(options, Pending.RunTimeout, options.run_timeout_seen);
        options.run_timeout_seen = true;
    } else if value == "--filter" {
        expect_value(options, Pending.Filter, options.filter_seen);
        options.filter_seen = true;
    } else if value == "--suite" {
        expect_value(options, Pending.Suite, options.suite_seen);
        options.suite_seen = true;
    } else if value == "--target" {
        options.pending = Pending.Target;
    } else if value == "--fail-fast" {
        if options.fail_fast {
            options.error = "--fail-fast may occur only once";
        }
        options.fail_fast = true;
    } else if value == "--keep-generated" {
        if options.keep_generated {
            options.error = "--keep-generated may occur only once";
        }
        options.keep_generated = true;
    } else if value == "--offline" {
        if options.offline {
            options.error = "--offline may occur only once";
        }
        options.offline = true;
    } else if value == "--help" {
        if options.help {
            options.error = "--help may occur only once";
        }
        options.help = true;
    } else {
        options.error = "unknown argument; supported commands are list, check-mirror and test";
    }
}

fn expect_value(options: Options&, pending: Pending, seen: bool) {
    if seen {
        options.error = "each option may occur only once";
    } else {
        options.pending = pending;
    }
}

fn consume_command(options: Options&, value: u8[:]) {
    if options.command != Command.None {
        options.error = "choose exactly one command";
    } else if value == "list" {
        options.command = Command.List;
    } else if value == "check-mirror" {
        options.command = Command.CheckMirror;
    } else {
        options.command = Command.Test;
    }
}

fn consume_value(options: Options&, value: u8[:]) {
    let pending = options.pending;
    options.pending = Pending.None;
    if pending == Pending.Filter {
        consume_filter(options, value);
        return;
    }
    if pending == Pending.Suite {
        consume_suite(options, value);
        return;
    }
    if pending == Pending.Target {
        consume_target(options, value);
        return;
    }
    if pending == Pending.Profile {
        if value == "debug" {
            options.profile = Profile.Debug;
        } else if value == "optimized" {
            options.profile = Profile.Optimized;
        } else {
            options.error = "--profile must be debug or optimized";
        }
        return;
    }
    if pending == Pending.CacheRoot {
        consume_cache_root(options, value);
        return;
    }
    if pending == Pending.CompileTimeout || pending == Pending.RunTimeout {
        consume_timeout(options, pending, value);
        return;
    }
    consume_path_value(options, pending, value);
}

fn consume_cache_root(options: Options&, value: u8[:]) {
    if value.len == 0 || (value.len >= 2 && value[..2] == "--") {
        options.error = "--cache-root requires a nonempty path (use ./ for paths beginning with --)";
        return;
    }
    if value.len > 4096 {
        options.error = "--cache-root exceeds 4096 bytes";
        return;
    }
    for byte in value {
        if byte == 0 {
            options.error = "--cache-root must not contain NUL bytes";
            return;
        }
    }
    options.cache_root.append(value);
}

fn consume_timeout(options: Options&, pending: Pending, value: u8[:]) {
    if value.len == 0 || (value.len >= 2 && value[..2] == "--") {
        options.error = "option requires a nonempty value (use ./ for paths beginning with --)";
        return;
    }
    let seconds = timeout_seconds(value);
    if seconds == 0 {
        options.error = "timeout must be an integer from 1 through 86400 seconds";
    } else if pending == Pending.CompileTimeout {
        options.compile_timeout_seconds = seconds;
    } else {
        options.run_timeout_seconds = seconds;
    }
}

fn consume_path_value(options: Options&, pending: Pending, value: u8[:]) {
    if value.len == 0 || (value.len >= 2 && value[..2] == "--") {
        options.error = "option requires a nonempty value (use ./ for paths beginning with --)";
        return;
    }
    if value.len > 4096 {
        options.error = "path exceeds 4096 bytes";
        return;
    }
    for byte in value {
        if byte == 0 {
            options.error = "paths must not contain NUL bytes";
            return;
        }
    }
    if pending == Pending.Project {
        options.project.append(value);
    } else if pending == Pending.CoverageOutput {
        options.coverage_output.append(value);
    } else {
        options.compiler.append(value);
    }
}

fn consume_target(options: Options&, value: u8[:]) {
    if value == "all" {
        if options.target_all || options.target_count > 0 {
            options.error = "--target all cannot be repeated or combined with target names";
        } else {
            options.target_all = true;
        }
        return;
    }
    if options.target_all {
        options.error = "--target all cannot be combined with target names";
        return;
    }
    if value.len == 0 || value.len > 48 || value[0] < 'a' || value[0] > 'z' {
        options.error = "--target requires a valid target name or all";
        return;
    }
    for byte in value {
        if !((byte >= 'a' && byte <= 'z') || (byte >= '0' && byte <= '9') || byte == '_') {
            options.error = "--target requires a valid target name or all";
            return;
        }
    }
    var start: i64 = 0;
    while start < options.targets.len {
        var end = start;
        while end < options.targets.len && options.targets[end] != 0 {
            end += 1;
        }
        if options.targets[start..end] == value {
            options.error = "--target name may occur only once";
            return;
        }
        start = end + 1;
    }
    if options.targets.len + value.len + 1 > 4096 {
        options.error = "combined --target names exceed 4096 bytes";
        return;
    }
    options.targets.append(value);
    options.targets.push(0);
    options.target_count += 1;
}

fn consume_filter(options: Options&, value: u8[:]) {
    if value.len > 4096 {
        options.error = "--filter exceeds 4096 bytes";
        return;
    }
    for byte in value {
        if byte == 0 {
            options.error = "--filter must not contain NUL bytes";
            return;
        }
    }
    options.filter.append(value);
}

fn consume_suite(options: Options&, value: u8[:]) {
    if value == "unit" {
        options.suite = selection::Suite.Unit;
    } else if value == "integration" {
        options.suite = selection::Suite.Integration;
    } else if value == "all" {
        options.suite = selection::Suite.All;
    } else {
        options.error = "--suite must be unit, integration or all";
    }
}

fn timeout_seconds(value: u8[:]) -> i64 {
    var result: i64 = 0;
    for byte in value {
        if byte < '0' || byte > '9' || result > 8640 {
            return 0;
        }
        result = result * 10 + (byte - '0');
        if result > 86400 {
            return 0;
        }
    }
    return result;
}

// Report identity defaults for a run that ends before finish() can apply them, such as a
// usage error after the test command. Length, not the "seen" flags, decides: a failed
// option value leaves the flag set but the buffer empty, and the report still needs the
// documented default path. finish() applies the same defaults for every parsed invocation,
// so the two paths cannot write to different paths.
fn report_defaults(options: Options&) {
    if options.project.len == 0 {
        options.project.append(".");
    }
    if options.coverage_output.len == 0 {
        options.coverage_output.append("coverage/goose.json");
    }
}

fn finish(options: Options&) {
    if options.error.len > 0 {
        return;
    }
    if options.pending != Pending.None {
        options.error = "option requires a value";
        return;
    }
    if options.command == Command.None && !options.help {
        options.error = "a command is required: list, check-mirror or test";
        return;
    }
    if options.command != Command.Test
        && (options.compiler_seen || options.profile_seen || options.cache_root_seen || options.offline
        || options.compile_timeout_seen || options.run_timeout_seen || options.fail_fast
        || options.keep_generated) {
        options.error = "compiler, profile, cache-root, offline, timeout, fail-fast and keep-generated require test";
        return;
    }
    if options.command != Command.Test
        && (options.coverage_output_seen || options.no_coverage_seen || options.coverage_strict_seen) {
        options.error = "coverage options require test";
        return;
    }
    if options.no_coverage_seen && (options.coverage_output_seen || options.coverage_strict_seen) {
        options.error = "--no-coverage conflicts with --coverage-output and --coverage-strict";
        return;
    }
    if options.command == Command.None && (options.target_count > 0 || options.target_all) {
        options.error = "target selection requires list, check-mirror or test";
        return;
    }
    if options.command != Command.List && options.command != Command.Test
        && (options.filter_seen || options.suite_seen) {
        options.error = "filter and suite options require list or test";
        return;
    }
    if !options.compiler_seen {
        options.compiler.append("goose");
    }
    report_defaults(options);
}

fn help_text() -> const u8[:] {
    return """
Usage: goosetest <list|check-mirror|test> [--project PATH] [--help]
       goosetest --help

list          List selected stable IDs, source locations, kinds and disabled reasons.
test          Discover, generate, compile and execute.
check-mirror  Validate full layout and declarations; report file correspondence.
--project     Project directory; defaults to current directory. May precede command.
--target NAME                 Select a configured target; repeatable. --target all selects all.
--compiler PATH                Test compiler executable; default goose, resolved through PATH.
--profile debug|optimized      Compiler profile for test; default debug.
--cache-root PATH              Test workspace cache base; default GOOSETEST_CACHE or user cache.
--offline                      Test only: do not fetch missing compiler dependencies.
The cache base must be absolute; the per-project key is sha256(realpath(project)).
--compile-timeout-seconds N     Compilation deadline; default 120 seconds.
--run-timeout-seconds N         Execution deadline; default 120 seconds.
Timeouts accept integers 1 through 86400; termination grace is 1 second.
--filter TEXT                  Literal stable-ID substring for list/test; default empty (all).
--suite unit|integration|all    Case kind for list/test; default all.
--fail-fast                    Test only: finish case/suite cleanup, then stop further bodies.
--keep-generated               Test only: keep .goosetest_runner.goose after the build and print its path.
--coverage-output PATH         Test only: report path; default coverage/goose.json.
--no-coverage                  Test only: disable coverage collection and report writing.
--coverage-strict              Test only: coverage failure exits 2; default warns and preserves status.
Coverage is on by default for test; failures warn unless --coverage-strict.
Coverage builds use a separate compiler cache partition; toggling --no-coverage may rebuild.
Filter text is at most 4096 bytes; an explicit empty filter matches all IDs.
--help        Show help; other arguments must still be valid. No project is scanned.

Legacy layout requires src/ and test/ mirrors; integration/ is optional.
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
Exit: 0 valid list/audit/help or completed passing tests; 1 executed assertion failures;
2 usage, discovery, generation, compilation, process, deadline or incomplete-run error.
Cancellation preserves conventional interruption status. Mirror counts are not code coverage.
""";
}
