// Incremental CLI grammar owns every value beyond temporary argv storage.
namespace arguments;

import src.discovery.selection;
import src.fuzz.engine;
import src.help;

enum Command {
    None,
    List,
    CheckMirror,
    Test,
    Fuzz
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
    Target,
    FuzzTime,
    FuzzRuns,
    FuzzEngine,
    FuzzCc,
    FuzzCorpus,
    FuzzArtifacts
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
    fuzz_time_seconds: i64 = 0,
    fuzz_time_seen: bool = false,
    fuzz_runs: i64 = 0,
    fuzz_runs_seen: bool = false,
    fuzz_engine: fuzz_engine::Engine = fuzz_engine::Engine.Auto,
    fuzz_engine_seen: bool = false,
    fuzz_cc: u8[..4096] = [],
    fuzz_cc_seen: bool = false,
    fuzz_corpus: u8[..4096] = [],
    fuzz_corpus_seen: bool = false,
    fuzz_artifacts: u8[..4096] = [],
    fuzz_artifacts_seen: bool = false,
    no_sanitizers: bool = false,
    error: const u8[:] = "",
}

fn profile_name(profile: Profile) -> const u8[:] {
    return if profile == Profile.Optimized { "optimized" } else { "debug" };
}

fn selection_options(options: Options&) -> selection::Options {
    return selection::Options { filter: options.filter, suite: options.suite };
}

fn new_options(project: u8[>..]&) -> Options {
    assert(project.len == 0);
    return Options { project: project, .. };
}

fn consume(options: Options&, value: u8[:]) {
    if options.error.len > 0 {
        return;
    }
    if options.pending != Pending.None {
        consume_value(options, value);
        return;
    }
    if value == "list" || value == "check-mirror" || value == "test" || value == "fuzz" {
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
    } else if !consume_fuzz_option(options, value) {
        options.error = "unknown argument; supported commands are list, check-mirror, test and fuzz";
    }
}

fn consume_fuzz_option(options: Options&, value: u8[:]) -> bool {
    if value == "--fuzz-time-seconds" {
        expect_value(options, Pending.FuzzTime, options.fuzz_time_seen);
        options.fuzz_time_seen = true;
    } else if value == "--fuzz-runs" {
        expect_value(options, Pending.FuzzRuns, options.fuzz_runs_seen);
        options.fuzz_runs_seen = true;
    } else if value == "--fuzz-engine" {
        expect_value(options, Pending.FuzzEngine, options.fuzz_engine_seen);
        options.fuzz_engine_seen = true;
    } else if value == "--fuzz-cc" {
        expect_value(options, Pending.FuzzCc, options.fuzz_cc_seen);
        options.fuzz_cc_seen = true;
    } else if value == "--fuzz-corpus" {
        expect_value(options, Pending.FuzzCorpus, options.fuzz_corpus_seen);
        options.fuzz_corpus_seen = true;
    } else if value == "--fuzz-artifacts" {
        expect_value(options, Pending.FuzzArtifacts, options.fuzz_artifacts_seen);
        options.fuzz_artifacts_seen = true;
    } else if value == "--no-sanitizers" {
        if options.no_sanitizers {
            options.error = "--no-sanitizers may occur only once";
        }
        options.no_sanitizers = true;
    } else {
        return false;
    }
    return true;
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
    } else if value == "fuzz" {
        options.command = Command.Fuzz;
    } else {
        options.command = Command.Test;
    }
}

fn consume_value(options: Options&, value: u8[:]) {
    let pending = options.pending;
    options.pending = Pending.None;
    if pending == Pending.Filter {
        consume_filter(options, value);
    } else if pending == Pending.Suite {
        consume_suite(options, value);
    } else if pending == Pending.Target {
        consume_target(options, value);
    } else if pending == Pending.Profile {
        if value == "debug" {
            options.profile = Profile.Debug;
        } else if value == "optimized" {
            options.profile = Profile.Optimized;
        } else {
            options.error = "--profile must be debug or optimized";
        }
    } else if pending == Pending.CacheRoot {
        consume_cache_root(options, value);
    } else if pending == Pending.CompileTimeout || pending == Pending.RunTimeout
        || pending == Pending.FuzzTime {
            consume_timeout(options, pending, value);
    } else if pending == Pending.FuzzRuns {
        consume_fuzz_runs(options, value);
    } else if pending == Pending.FuzzEngine {
        if fuzz_engine::valid_engine_name(value) {
            options.fuzz_engine = fuzz_engine::parse_engine(value);
        } else {
            options.error = "--fuzz-engine must be auto, libfuzzer or honggfuzz";
        }
    } else {
        consume_path_value(options, pending, value);
    }
}

fn consume_fuzz_runs(options: Options&, value: u8[:]) {
    if value.len == 0 || (value.len >= 2 && value[..2] == "--") {
        options.error = "--fuzz-runs requires a positive integer";
        return;
    }
    let count = parse_positive(value, 1000000000);
    if count == 0 {
        options.error = "--fuzz-runs must be an integer from 1 through 1000000000";
        return;
    }
    options.fuzz_runs = count;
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
    } else if pending == Pending.FuzzTime {
        options.fuzz_time_seconds = seconds;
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
    } else if pending == Pending.FuzzCc {
        options.fuzz_cc.append(value);
    } else if pending == Pending.FuzzCorpus {
        options.fuzz_corpus.append(value);
    } else if pending == Pending.FuzzArtifacts {
        options.fuzz_artifacts.append(value);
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
    } else if value == "fuzz" {
        options.suite = selection::Suite.Fuzz;
    } else if value == "all" {
        options.suite = selection::Suite.All;
    } else {
        options.error = "--suite must be unit, integration, fuzz or all";
    }
}

fn parse_positive(value: u8[:], limit: i64) -> i64 {
    var result: i64 = 0;
    for byte in value {
        if byte < '0' || byte > '9' || result > limit / 10 {
            return 0;
        }
        result = result * 10 + (byte - '0');
        if result > limit {
            return 0;
        }
    }
    return result;
}

fn timeout_seconds(value: u8[:]) -> i64 {
    return parse_positive(value, 86400);
}

// Report identity defaults for a run that ends before finish() can apply them.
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
        options.error = "a command is required: list, check-mirror, test or fuzz";
        return;
    }
    finish_command_checks(options);
    if options.error.len > 0 {
        return;
    }
    if !options.compiler_seen {
        options.compiler.append("goose");
    }
    report_defaults(options);
}

fn finish_command_checks(options: Options&) {
    let runs_code = options.command == Command.Test || options.command == Command.Fuzz;
    if !runs_code && (options.compiler_seen || options.cache_root_seen || options.offline
        || options.compile_timeout_seen || options.run_timeout_seen || options.fail_fast
        || options.keep_generated) {
            options.error = "compiler, cache-root, offline, timeout, fail-fast and keep-generated require test or fuzz";
    } else if options.command != Command.Test && options.profile_seen {
        options.error = "--profile requires test";
    } else if options.command != Command.Fuzz && (options.fuzz_time_seen || options.fuzz_runs_seen
        || options.fuzz_engine_seen || options.fuzz_cc_seen || options.fuzz_corpus_seen
        || options.fuzz_artifacts_seen || options.no_sanitizers) {
            options.error = "fuzz options require fuzz";
    } else if options.command != Command.Test
        && (options.coverage_output_seen || options.no_coverage_seen || options.coverage_strict_seen) {
            options.error = "coverage options require test";
    } else if options.no_coverage_seen && (options.coverage_output_seen || options.coverage_strict_seen) {
        options.error = "--no-coverage conflicts with --coverage-output and --coverage-strict";
    } else if options.command == Command.None && (options.target_count > 0 || options.target_all) {
        options.error = "target selection requires list, check-mirror, test or fuzz";
    } else if options.command != Command.List && options.command != Command.Test
        && options.command != Command.Fuzz && options.filter_seen {
            options.error = "--filter requires list, test or fuzz";
    } else if options.command != Command.List && options.command != Command.Test && options.suite_seen {
        options.error = "--suite requires list or test";
    }
}

fn help_text() -> const u8[:] {
    return help::text();
}
