// All selected targets pass discovery and syntax preflight before output or execution starts.
namespace cli;

import os;
import std;

import src.arguments;
import src.cli_output;
import src.config.load;
import src.config.model;
import src.coverage.collector;
import src.coverage.runner;
import src.discovery.errors;
import src.discovery.files;
import src.discovery.manifest;
import src.discovery.mirror;
import src.discovery.model;
import src.discovery.paths;
import src.discovery.selection;
import src.execution.command;
import src.execution.pipeline;
import src.execution.targets;
import src.platform.filesystem;
import src.platform.staging;

struct TargetExecution {
    selected: i64[:],
    match_counts: i64[:],
    executable_counts: i64[:],
    workspace: const u8[:],
    fd: i32,
}

struct RenderInput {
    target_index: i64,
    target: command::Target,
}

fn run(options: arguments::Options&) -> i32 {
    if options.error.len > 0 {
        write_stderr(str("ERROR: ", options.error, "\n", arguments::help_text()));
        // A usage error after the test command is recognized is still a run that ends before
        // any target, so it must not leave a previous successful report looking current. An
        // error that occurs before the command token leaves the report untouched: the run
        // cannot be attributed to test. A malformed --project value is also not attributable
        // to a directory, so it never writes a report under an unrelated cwd.
        if options.command == arguments::Command.Test
            && (!options.project_seen || options.project.len > 0) {
            arguments::report_defaults(options);
            abandon_run(options, false);
        }
        return 2;
    }
    if options.help {
        write_stdout(arguments::help_text());
        return 0;
    }
    if options.command == arguments::Command.Test && !valid_epoch() {
        abandon_run(options, false);
        return 2;
    }
    var config_text: u8[>..] = [];
    var config_targets: config::Target[>..] = [];
    var config_roots: config::TestRoot[>..] = [];
    var config_exclusions: config::Exclusion[>..] = [];
    var config_pairs: config::MirrorPair[>..] = [];
    var config_packages: config::Package[>..] = [];
    var configuration = config::new_configuration(
        config_text, config_targets, config_roots, config_exclusions, config_pairs, config_packages
    );
    if config::load(configuration, options.project) != 0 {
        write_stderr(str("ERROR: ", configuration.field, ": ", configuration.error, "\n"));
        abandon_run(options, configuration.configured);
        incomplete();
        return 2;
    }
    return run_project(options, configuration);
}

// The C compiler inherits SOURCE_DATE_EPOCH and rejects anything outside its own range, so
// an invalid value would fail the build before the report could fall back. Presence and
// emptiness are separate: POSIX getenv returns an empty string for a set-but-empty variable,
// and the compiler inherits that empty value, so only an unset variable is acceptable.
// Validation happens once, as a usage error, so the diagnostic names the variable instead of
// a compiler error. Other commands never build and never consult the variable.
fn valid_epoch() -> bool {
    var raw: u8[>..] = [];
    if !env("SOURCE_DATE_EPOCH", raw) {
        return true;
    }
    if raw.len > 0 && coverage::parse_epoch(raw[..]) >= 0 {
        return true;
    }
    write_stderr(str("ERROR: SOURCE_DATE_EPOCH must be a non-negative decimal integer of ",
        "Unix seconds no greater than ", coverage::MAX_EPOCH,
        ", without a sign or leading zeros.\n"));
    return false;
}

fn run_project(options: arguments::Options&, configuration: config::Configuration&) -> i32 {
    var selected: i64[>..] = [];
    if !resolve_targets(options, configuration, selected) {
        abandon_run(options, configuration.configured);
        incomplete();
        return 2;
    }
    var files: discovery::SourceFile[>..] = [];
    var roots: discovery::RootRecord[>..] = [];
    var exclusions: discovery::ExclusionRule[>..] = [];
    var paths: u8[>..] = [];
    var sources: u8[>..] = [];
    var error_path: u8[>..] = [];
    var buffers = discovery::InventoryBuffers {
        files: files,
        roots: roots,
        exclusions: exclusions,
        paths: paths,
        sources: sources,
        error_path: error_path,
    };
    var inventory = discovery::new_inventory(buffers);
    if configuration.configured {
        discovery::scan_configured(inventory, options.project, configuration, selected);
    } else {
        discovery::scan(inventory, options.project);
    }
    if discovery::status(inventory) != 0 {
        write_stderr(str("ERROR: ", cli_output::escaped(discovery::error_text(inventory)), "\n"));
        abandon_run(options, configuration.configured);
        incomplete();
        return 2;
    }
    return run_selected(options, configuration, selected, inventory);
}

fn run_selected(
    options: arguments::Options&, configuration: config::Configuration&, selected: i64[:],
    inventory: discovery::Inventory&
) -> i32 {
    var total_matches: i64 = 0;
    var match_counts: i64[>..] = [];
    var executable_counts: i64[>..] = [];
    for target_index in selected {
        let target = selected_target(configuration, target_index, "");
        var executable: i64 = 0;
        let count = preflight_target(options, inventory, configuration, target_index, target, executable);
        if count < 0 {
            abandon_run(options, configuration.configured);
            return 2;
        }
        match_counts.push(count);
        executable_counts.push(executable);
        total_matches += count;
    }
    if options.command != arguments::Command.CheckMirror && total_matches == 0 {
        write_stderr("ERROR: selection matched zero cases; no tests executed.\n");
        abandon_run(options, configuration.configured);
        incomplete();
        return 2;
    }
    if options.command == arguments::Command.Test {
        return execute_targets(options, configuration, inventory, selected, match_counts, executable_counts);
    }
    var status: i32 = 0;
    for target_index in selected {
        let target = selected_target(configuration, target_index, "");
        let result = render_report_target(options, inventory, RenderInput {
                target_index: target_index,
                target: target
            });
        if result.status == 2 {
            return 2;
        }
        if result.status == 1 {
            status = 1;
        }
    }
    return status;
}

fn execute_targets(
    options: arguments::Options&, configuration: config::Configuration&, inventory: discovery::Inventory&,
    selected: i64[:], match_counts: i64[:], executable_counts: i64[:]
) -> i32 {
    var workspace: u8[>..] = [];
    let fd = create_execution_lock(options, configuration, selected, match_counts, workspace);
    if fd < 0 {
        // Another run owns the lock and therefore its report: abort without replacing it.
        if !staging::contended(fd) {
            abandon_run(options, configuration.configured);
        }
        return 2;
    }
    var results: targets::Result[>..] = [];
    targets::initialize_results(results, match_counts);
    let execution = TargetExecution {
        selected: selected,
        match_counts: match_counts,
        executable_counts: executable_counts,
        workspace: workspace[..],
        fd: fd,
    };
    var coverage_arena: u8[>..] = [];
    var coverage_hits: coverage::HitRecord[>..] = [];
    var coverage_files: coverage::Span[>..] = [];
    var coverage_targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: !options.no_coverage,
            configured: configuration.configured,
            project: options.project,
            output: options.coverage_output,
            profile: arguments::profile_name(options.profile),
            suite: selection::suite_name(options.suite),
            filter: options.filter,
            filtered: options.filter.len > 0 || options.suite != selection::Suite.All,
            fail_fast: options.fail_fast,
            strict: options.coverage_strict,
        }, coverage_arena, coverage_hits, coverage_files, coverage_targets);
    run_selected_targets(options, configuration, inventory, execution, results, collector);
    var status = targets::aggregate(results);
    let closed = filesystem::close_project(fd);
    if closed != 0 {
        write_stderr(str("ERROR: execution lock release: ", closed, "\n"));
        status = 2;
    }
    // A selected target can fail before coverage preparation (generation, ephemeral
    // staging, cache setup). It has no provider record, yet the CLI summary names it
    // incomplete. Record it once here so the report cannot claim a complete run or omit the
    // failed target while a successful sibling still contributes its data.
    record_missing_targets(configuration, selected, results, collector);
    // A selected target that never ran (fail-fast or a fatal earlier target) produced no
    // coverage data and is not reported as a target, but the run is not complete either. An
    // incomplete or cancelled target is incomplete by definition, even if a future path
    // forgets to record it.
    var incomplete_run = false;
    for result in results {
        if result.state == targets::State.NotRun || result.state == targets::State.Incomplete
            || result.state == targets::State.Cancelled {
            incomplete_run = true;
        }
    }
    let completion = coverage::finish_report(collector, status, incomplete_run);
    status = completion.status;
    print_target_summary(options, configuration, selected, results, status);
    if collector.config.enabled {
        write_stdout(coverage::summary_line(completion.covered, completion.functions,
            completion.path));
    }
    return status;
}

fn record_missing_targets(configuration: config::Configuration&, selected: i64[:],
    results: targets::Result[:], collector: coverage::Collector&) {
    if !collector.config.enabled {
        return;
    }
    for target_index, offset in selected {
        let state = results[offset].state;
        if state != targets::State.Incomplete && state != targets::State.Cancelled {
            continue;
        }
        let target = selected_target(configuration, target_index, "");
        let label = target_label(target);
        if coverage::has_target(collector, label) {
            continue;
        }
        // Failures that reach a recording site carry their own bounded stage cause and the
        // prepared plan's toolchain; this backstop covers a selected target that ends
        // incomplete or cancelled without any record at all, so the report never omits it.
        let message: const u8[:] = if state == targets::State.Cancelled {
            "target was cancelled before coverage collection"
        } else {
            "target did not reach coverage collection"
        };
        coverage::add_failure(collector, label, coverage::TargetStatus.Failed, message, "",
            coverage::Backend.Unknown);
    }
}

// A test run that ends before the target loop would leave a previous successful report in
// place, looking current. With coverage enabled, publish the explicit incomplete zero-record
// document instead (one run_incomplete warning plus the literal selection flags). The
// no-identity fallback stays for callers that never know a target; --no-coverage never
// writes or deletes anything. A run that loses the execution lock to an active run must not
// call this: the active run owns the report.
fn abandon_run(options: arguments::Options&, configured: bool) {
    if options.command != arguments::Command.Test || options.no_coverage {
        return;
    }
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            configured: configured,
            project: options.project,
            output: options.coverage_output,
            profile: arguments::profile_name(options.profile),
            suite: selection::suite_name(options.suite),
            filter: options.filter,
            filtered: options.filter.len > 0 || options.suite != selection::Suite.All,
            fail_fast: options.fail_fast,
            strict: options.coverage_strict,
        }, arena, hits, files, targets);
    coverage::finish_report(collector, 2, false, "run ended before any target executed");
}

// One out-of-tree workspace lock covers every selected target, so consecutive targets safely
// reuse the same ephemeral root pair while the cache directory is created exactly once.
fn create_execution_lock(options: arguments::Options&, configuration: config::Configuration&,
    selected: i64[:], match_counts: i64[:], workspace: u8[>..]&) -> i32 {
    var first_target_index: i64 = -2;
    for target_index, offset in selected {
        if match_counts[offset] > 0 {
            first_target_index = target_index;
            break;
        }
    }
    assert(first_target_index != -2);
    let fd = staging::workspace(options.project, options.cache_root, workspace);
    if fd < 0 {
        if staging::contended(fd) {
            write_stderr(
                "ERROR: another goosetest run holds the execution lock; this run is incomplete and leaves the active run's coverage report untouched.\n");
            return fd;
        }
        write_stderr(str("ERROR: workspace cache for project ", options.project, ": native error ",
            -fd, "; check --cache-root, GOOSETEST_CACHE, XDG_CACHE_HOME and directory permissions. ",
            "Run incomplete.\n"));
        return fd;
    }
    return fd;
}

fn run_selected_targets(options: arguments::Options&, configuration: config::Configuration&,
    inventory: discovery::Inventory&, execution: TargetExecution, results: targets::Result[:],
    collector: coverage::Collector&) {
    for target_index, offset in execution.selected {
        if execution.match_counts[offset] == 0 {
            let target = selected_target(configuration, target_index, execution.workspace);
            write_stdout(str("TARGET ", target_label(target), ": selection excluded; no compiler call\n"));
            continue;
        }
        let target = selected_target(configuration, target_index, execution.workspace);
        write_stdout(cli_output::target_header(target_label(target), arguments::profile_name(options.profile)));
        let result = render_target(options, inventory, configuration, RenderInput {
                target_index: target_index,
                target: target
            }, collector);
        let outcome = targets::from_execution(result.status, execution.executable_counts[offset],
            result.continue_allowed);
        results[offset] = outcome;
        if !targets::should_continue(outcome, options.fail_fast) {
            break;
        }
    }
}

fn print_target_summary(options: arguments::Options&, configuration: config::Configuration&,
    selected: i64[:], results: targets::Result[:], status: i32) {
    write_stdout(str("Target summary (profile ", arguments::profile_name(options.profile), "):\n"));
    for target_index, offset in selected {
        let target = selected_target(configuration, target_index, "");
        write_stdout(cli_output::target_summary(target_label(target), arguments::profile_name(options.profile),
            results[offset]));
    }
    write_stdout(cli_output::aggregate_status(status));
}

fn resolve_targets(options: arguments::Options&, configuration: config::Configuration&, selected: i64[>..]&) -> bool {
    if !configuration.configured {
        if options.target_count > 0 {
            if options.targets != "default\0" {
                write_stderr("ERROR: target is not configured: default\n");
                return false;
            }
        }
        selected.push(-1);
        return true;
    }
    if options.target_count == 0 && !options.target_all {
        for index in 0..configuration.targets.len {
            selected.push(index);
        }
    } else if options.target_all {
        for index in 0..configuration.targets.len {
            selected.push(index);
        }
    } else {
        var start: i64 = 0;
        while start < options.targets.len {
            var end = start;
            while end < options.targets.len && options.targets[end] != 0 {
                end += 1;
            }
            let name = options.targets[start..end];
            var found: i64 = -1;
            for index in 0..configuration.targets.len {
                let target = configuration.targets[index];
                if config::text_value(configuration, target.name) == name {
                    found = index;
                    break;
                }
            }
            if found < 0 {
                write_stderr(str("ERROR: unknown target: ", name, "\n"));
                return false;
            }
            selected.push(found);
            start = end + 1;
        }
    }
    sort(selected) {
        a,
        b => discovery::bytewise_less(
            config::text_value(configuration, configuration.targets[a].name),
            config::text_value(configuration, configuration.targets[b].name)
        )
    };
    return true;
}

// Configured and zero-root targets share one deterministic ephemeral root; the target's
// workspace path and configured build sidecar are carried in command::Target.
fn selected_target(configuration: config::Configuration&, target_index: i64,
    workspace: const u8[:]) -> command::Target {
    if target_index < 0 {
        return command::Target {
            name: "",
            build: "",
            workspace: workspace,
        };
    }
    let target = configuration.targets[target_index];
    return command::Target {
        name: config::text_value(configuration, target.name),
        build: config::target_build(configuration, target),
        workspace: workspace,
    };
}

fn preflight_target(
    options: arguments::Options&, inventory: discovery::Inventory&, configuration: config::Configuration&,
    target_index: i64, target: command::Target, executable: i64&
) -> i64 {
    var records: discovery::MirrorRecord[>..] = [];
    var audit = discovery::new_mirror_audit(records);
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var error_path: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, error_path);
    discovery::set_target_name(manifest, target.name);
    discovery::inspect_project(audit, manifest, inventory, target_index);
    if audit.disabled && options.command == arguments::Command.CheckMirror {
        write_stderr(cli_output::mirror_summary(audit));
        incomplete();
        return -1;
    }
    if !audit.disabled && discovery::mirror_status(audit) != 0 {
        report_mirror_errors(inventory, audit);
        incomplete();
        return -1;
    }
    if discovery::project_status(audit, manifest) != 0 {
        write_stderr(str("ERROR: ", discovery::manifest_error_text(manifest), "\n"));
        incomplete();
        return -1;
    }
    if options.command == arguments::Command.CheckMirror {
        return 0;
    }
    let count = selection::count(manifest, arguments::selection_options(options));
    executable = executable_count(manifest, arguments::selection_options(options));
    if options.command == arguments::Command.Test && count > 0 {
        if !valid_build_input(options, configuration, target_index) {
            incomplete();
            return -1;
        }
        if !command::preflight(options, configuration, target_index, target) {
            incomplete();
            return -1;
        }
    }
    return count;
}

fn executable_count(manifest: discovery::Manifest&, selected: selection::Options) -> i64 {
    var count: i64 = 0;
    for entry in manifest.cases {
        if !entry.disabled && selection::matches(manifest, entry, selected) {
            count += 1;
        }
    }
    return count;
}

// A configured build sidecar must be a regular project file before any project write, so a
// missing or symlinked path fails the run with an untouched working tree.
fn valid_build_input(options: arguments::Options&, configuration: config::Configuration&,
    target_index: i64) -> bool {
    if target_index < 0 {
        return true;
    }
    let build = config::target_build(configuration, configuration.targets[target_index]);
    if build.len == 0 {
        return true;
    }
    let project = filesystem::open_root(options.project);
    if project < 0 {
        write_stderr(str("ERROR: project directory for target build ", build, ": native error ",
            -project, "\n"));
        return false;
    }
    let found = filesystem::kind(project, build);
    let closed = filesystem::close_project(project);
    if found != filesystem::FILE {
        write_stderr(str("ERROR: target build ", build,
            " must be a regular file inside the project.\n"));
        return false;
    }
    if closed != 0 {
        write_stderr(str("ERROR: project directory release for target build ", build,
            ": native error ", -closed, "\n"));
        return false;
    }
    return true;
}

fn render_target(
    options: arguments::Options&, inventory: discovery::Inventory&,
    configuration: config::Configuration&, input: RenderInput, collector: coverage::Collector&
) -> command::Result {
    var records: discovery::MirrorRecord[>..] = [];
    var audit = discovery::new_mirror_audit(records);
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var error_path: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, error_path);
    discovery::set_target_name(manifest, input.target.name);
    discovery::inspect_project(audit, manifest, inventory, input.target_index);
    return pipeline::run_locked(options, command::MirrorInputs {
            manifest: manifest,
            audit: audit,
        }, configuration, input.target_index, input.target, collector);
}

fn render_report_target(
    options: arguments::Options&, inventory: discovery::Inventory&, input: RenderInput
) -> command::Result {
    var records: discovery::MirrorRecord[>..] = [];
    var audit = discovery::new_mirror_audit(records);
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var error_path: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, error_path);
    discovery::set_target_name(manifest, input.target.name);
    discovery::inspect_project(audit, manifest, inventory, input.target_index);
    if options.command == arguments::Command.List {
        list_cases(manifest, arguments::selection_options(options), options.filter_seen || options.suite_seen);
    } else {
        for record in audit.records {
            write_stdout(str(discovery::mirror_record_text(inventory, record), "\n"));
        }
        write_stdout(cli_output::mirror_summary(audit));
    }
    return command::Result {
        status: 0,
        continue_allowed: true,
    };
}

fn target_label(target: command::Target) -> const u8[:] {
    if target.name.len == 0 {
        return "default";
    }
    return target.name;
}

fn report_mirror_errors(inventory: discovery::Inventory&, audit: discovery::MirrorAudit&) {
    for record in audit.records {
        if record.kind != discovery::MirrorKind.Matched {
            write_stderr(str(discovery::mirror_record_text(inventory, record), "\n"));
        }
    }
    write_stderr(cli_output::mirror_summary(audit));
}

fn list_cases(manifest: discovery::Manifest&, selected: selection::Options, explicit: bool) {
    for entry in manifest.cases {
        if !selection::matches(manifest, entry, selected) {
            continue;
        }
        write_stdout(cli_output::case_line(manifest, entry));
        if entry.has_display {
            write_stdout(str("      display: ", cli_output::escaped(discovery::manifest_text(manifest,
                entry.display_name)), "\n"));
        }
        if entry.disabled {
            write_stdout(str("      disabled: ", cli_output::escaped(discovery::manifest_text(manifest,
                entry.disabled_reason)), "\n"));
        }
    }
    if explicit {
        write_stdout(cli_output::selection_summary(manifest, selected));
    } else {
        write_stdout(cli_output::case_summary(manifest));
    }
}

fn incomplete() {
    write_stderr("Discovery incomplete; no tests executed.\n");
}
