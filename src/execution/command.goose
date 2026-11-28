// Sequential build/run policy keeps one ephemeral root pair alive only across goose build.
namespace command;

import os;
import std;

import src.arguments;
import src.config.model;
import src.coverage.collect;
import src.coverage.collector;
import src.discovery.manifest;
import src.discovery.mirror;
import src.discovery.project_imports;
import src.execution.build;
import src.execution.root_inputs;
import src.execution.runtime_locator;
import src.generation.model;
import src.generation.runner;
import src.platform.filesystem;
import src.platform.process;
import src.platform.staging;

// The ephemeral root is deterministic so compiler caches stay warm, and its sidecar shares
// the same basename so goose picks it up automatically.
let RUNNER_ENTRY: const u8[:] = ".goosetest_runner.goose";
let BUILDER_SIDECAR: const u8[:] = ".goosetest_runner.build";
let EPHEMERAL_SENTINEL: const u8[:] = "// goosetest:ephemeral-v1\n";
let MAX_BUILD_BYTES = 1048576;
let STALE_BINARY: const u8[:] = "tests";
let COMPLETION_RECORD: const u8[:] = "completion";

struct Target {
    name: const u8[:],
    build: const u8[:],
    workspace: const u8[:],
}

struct Result {
    status: i32,
    continue_allowed: bool,
}

struct Execution {
    target: Target,
    key: const u8[:],
    workspace: const u8[:],
    binary_path: const u8[:],
    completion_path: const u8[:],
}

// Buffers owned by run_locked: harvested imports, merged packages, and the resolved runtime
// all borrow from them, so they must outlive generation and execution.
struct SpecBuffers {
    imported: project_imports::Package[>..]&,
    texts: u8[>..]&,
    main_build: u8[>..]&,
    packages: generation::PackageImport[>..]&,
    runtime: u8[>..]&,
    diagnostic: u8[>..]&,
}

// A target that fails before coverage preparation has no plan and no toolchain claim: the
// report records the deterministic stage that failed, while stderr already carries the
// detailed native or compiler error.
fn record_stage_failure(collector: coverage::Collector&, target: Target, message: const u8[:]) {
    if !collector.config.enabled {
        return;
    }
    coverage::add_failure(collector, target_label(target), coverage::TargetStatus.Failed,
        message, "", coverage::Backend.Unknown);
}

// Once coverage::prepare succeeded, the plan knows the real compiler and backend, so a later
// stage failure (cache path or cache creation) is recorded with them instead of an empty
// identity.
fn record_cache_failure(collector: coverage::Collector&, plan: coverage::TargetPlan,
    target: Target, message: const u8[:]) {
    if !collector.config.enabled {
        return;
    }
    coverage::add_plan_failure(collector, plan, target_label(target),
        coverage::TargetStatus.Failed, message);
}

// Preflight resolves imports and the runtime package without writing anything, so a broken
// project configuration leaves the repository untouched.
fn preflight(options: arguments::Options&, configuration: config::Configuration&,
    target_index: i64, target: Target) -> bool {
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    var imported: project_imports::Package[>..] = [];
    var texts: u8[>..] = [];
    var main_build: u8[>..] = [];
    var packages: generation::PackageImport[>..] = [];
    var runtime: u8[>..] = [];
    var diagnostic: u8[>..] = [];
    var buffers = SpecBuffers {
        imported: imported,
        texts: texts,
        main_build: main_build,
        packages: packages,
        runtime: runtime,
        diagnostic: diagnostic,
    };
    // The assembled spec is only a resolution proof here; the target loop regenerates it
    // with the real workspace completion path.
    runner_spec(options, configuration, target_index, target, "", output, buffers);
    if output.error.len > 0 {
        write_stderr(str("ERROR: ", output.error, "\nRun incomplete; no tests executed.\n"));
        return false;
    }
    return true;
}

fn run_locked(options: arguments::Options&, manifest: discovery::Manifest&,
    audit: discovery::MirrorAudit&, configuration: config::Configuration&, target_index: i64,
    target: Target, collector: coverage::Collector&) -> Result {
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    var imported: project_imports::Package[>..] = [];
    var texts: u8[>..] = [];
    var main_build: u8[>..] = [];
    var packages: generation::PackageImport[>..] = [];
    var runtime: u8[>..] = [];
    var diagnostic: u8[>..] = [];
    var buffers = SpecBuffers {
        imported: imported,
        texts: texts,
        main_build: main_build,
        packages: packages,
        runtime: runtime,
        diagnostic: diagnostic,
    };
    var completion: u8[>..] = [];
    completion = completion_path(target);
    let spec = runner_spec(options, configuration, target_index, target, completion[..], output,
        buffers);
    if output.error.len == 0 {
        generation::generate(output, manifest, audit, spec,
            arguments::selection_options(options), options.fail_fast);
    }
    if generation::status(output) != 0 {
        write_stderr(str("ERROR: generation: ", output.error, "\nRun incomplete; no tests executed.\n"));
        record_stage_failure(collector, target, "test generation failed");
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    return materialize(options, output, target, buffers.main_build[..], collector);
}

// Merge configured packages over main.goose declarations, resolve the runtime package, and
// build the single spec the generator embeds. Failures are reported through the output.
fn runner_spec(options: arguments::Options&, configuration: config::Configuration&,
    target_index: i64, target: Target, completion: const u8[:], output: generation::Output&,
    buffers: SpecBuffers&) -> generation::RootSpec {
    var import_buffers = project_imports::Buffers {
        packages: buffers.imported,
        texts: buffers.texts,
        main_build: buffers.main_build,
    };
    var imports = project_imports::new_imports(import_buffers);
    project_imports::harvest(imports, options.project);
    if project_imports::status(imports) != 0 {
        generation::fail(output, "", str("cannot harvest project imports: ",
            project_imports::message(imports.error)));
        return generation::RootSpec {
            packages: buffers.packages,
        };
    }
    var merged: root_inputs::Package[>..] = [];
    if !root_inputs::merge_packages(configuration, target_index, imports, merged) {
        generation::fail(output, "", "project declares more than 64 packages");
        return generation::RootSpec {
            packages: buffers.packages,
        };
    }
    for entry in merged {
        buffers.packages.push(generation::PackageImport {
                name: entry.name,
                source: entry.source,
            });
    }
    var declared: u8[>..] = [];
    if target_index >= 0 {
        declared.append(config::package_source(configuration, target_index, "goosetest"));
    }
    if declared.len == 0 {
        declared.append(harvested_goosetest(imports));
    }
    // An unset variable leaves the buffer empty; the locator then searches bundled and
    // checkout candidates.
    var environment: u8[>..] = [];
    env("GOOSETEST_RUNTIME", environment);
    // A project that is itself the goosetest package declares the runtime with an
    // unqualified import: declaring "." as an external package would collide with the
    // project's own goosetest.goose facade.
    let self_hosted = declared.len == 0 && environment.len == 0
        && project_package(options.project);
    if !self_hosted && !resolve_runtime(options, declared[..], environment[..], output, buffers) {
        return generation::RootSpec {
            packages: buffers.packages,
        };
    }
    var setup = generation::EntryHook {
    };
    var teardown = generation::EntryHook {
    };
    if target_index >= 0 {
        let configured = configuration.targets[target_index];
        setup = entry_hook(root_inputs::hook(config::target_setup(configuration, configured)));
        teardown = entry_hook(root_inputs::hook(config::target_teardown(configuration, configured)));
    }
    return generation::RootSpec {
        packages: buffers.packages,
        goosetest_source: buffers.runtime[..],
        setup: setup,
        teardown: teardown,
        completion_path: completion,
        fail_fast: options.fail_fast,
    };
}

fn resolve_runtime(options: arguments::Options&, declared: u8[:], environment: u8[:],
    output: generation::Output&, buffers: SpecBuffers&) -> bool {
    if runtime_locator::resolve(runtime_locator::Request {
            declared: declared,
            project: options.project,
            executable: "",
            environment: environment,
            workdir: options.project,
        }, buffers.runtime, buffers.diagnostic) {
        return true;
    }
    generation::fail(output, "", str("cannot resolve the goosetest runtime package: ",
        buffers.diagnostic));
    return false;
}

fn entry_hook(source: root_inputs::Hook) -> generation::EntryHook {
    return generation::EntryHook {
        import_path: source.import_path,
        namespace_name: source.namespace_name,
        fn_name: source.fn_name,
    };
}

// A self-host project keeps the goosetest facade at its own root, so the unqualified import
// binds that facade instead of declaring a second package over the same directory.
fn project_package(project: u8[:]) -> bool {
    let fd = filesystem::open_root(project);
    if fd < 0 {
        return false;
    }
    let found = filesystem::kind(fd, "goosetest.goose");
    let closed = filesystem::close_project(fd);
    return found == filesystem::FILE && closed == 0;
}

fn harvested_goosetest(imports: project_imports::Imports&) -> const u8[:] {
    for index in 0..imports.packages.len {
        if project_imports::package_name(imports, index) == "goosetest" {
            return project_imports::package_source(imports, index);
        }
    }
    return "";
}

fn completion_path(target: Target) -> u8[>..] {
    return str(target.workspace, "/", target_key(target), "/", COMPLETION_RECORD);
}

fn target_key(target: Target) -> const u8[:] {
    if target.name.len == 0 {
        return "default";
    }
    return target.name;
}

fn target_label(target: Target) -> const u8[:] {
    return target_key(target);
}

fn prepare_workspace(options: arguments::Options&, target: Target,
    collector: coverage::Collector&) -> i32 {
    let key = target_key(target);
    let prepared = staging::prepare_dirs(target.workspace, key,
        arguments::profile_name(options.profile), false);
    if prepared != 0 {
        write_stderr(str("ERROR: workspace target directory for target ", target_label(target),
            ": native error ", -prepared, "; check --cache-root and directory permissions. ",
            "Run incomplete.\n"));
        record_stage_failure(collector, target, "cannot create the workspace target directory");
        return 2;
    }
    var target_dir: u8[>..] = [];
    target_dir = str(target.workspace, "/", key);
    let directory = filesystem::open_project(target_dir[..]);
    if directory < 0 {
        write_stderr(str("ERROR: workspace target directory for target ", target_label(target),
            ": native error ", -directory, "; run incomplete.\n"));
        record_stage_failure(collector, target, "cannot open the workspace target directory");
        return 2;
    }
    let binary_reset = staging::reset_file(directory, STALE_BINARY);
    let completion_reset = staging::reset_file(directory, COMPLETION_RECORD);
    let directory_closed = filesystem::close_project(directory);
    if binary_reset != 0 || completion_reset != 0 || directory_closed != 0 {
        let error = if binary_reset != 0 {
            binary_reset
        } else if completion_reset != 0 {
            completion_reset
        } else {
            directory_closed
        };
        write_stderr(str("ERROR: stale execution artifact removal for target ",
            target_label(target), ": native error ", -error, "; run incomplete.\n"));
        record_stage_failure(collector, target, "stale execution artifact removal failed");
        return 2;
    }
    return 0;
}

fn materialize(options: arguments::Options&, output: generation::Output&, target: Target,
    main_build: const u8[:], collector: coverage::Collector&) -> Result {
    let key = target_key(target);
    if prepare_workspace(options, target, collector) != 0 {
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    var build_source: u8[>..] = [];
    let build_status = build_input(options, target, main_build, build_source);
    if build_status != 0 {
        record_stage_failure(collector, target, "cannot read the target build sidecar");
        return Result {
            status: build_status,
            continue_allowed: true,
        };
    }
    let staged = stage_ephemeral(options, output, target, build_source[..]);
    if staged != 0 {
        record_stage_failure(collector, target, "cannot write the ephemeral runner");
        return Result {
            status: staged,
            continue_allowed: true,
        };
    }
    var plan = coverage::TargetPlan {
        ..
    };
    var binary_path: u8[>..] = [];
    binary_path = str(target.workspace, "/", key, "/", STALE_BINARY);
    var completion: u8[>..] = [];
    completion = str(target.workspace, "/", key, "/", COMPLETION_RECORD);
    if collector.config.enabled {
        plan = coverage::prepare(collector, options, target.workspace, key, RUNNER_ENTRY,
            binary_path[..]);
    }
    return build_and_execute(options, Execution {
            target: target,
            key: key,
            workspace: target.workspace,
            binary_path: binary_path[..],
            completion_path: completion[..],
        }, collector, plan);
}

// A configured build sidecar wins over main.build; either way the sidecar is mirrored with
// the ephemeral sentinel so staging only ever owns and removes its own file.
fn build_input(options: arguments::Options&, target: Target, main_build: const u8[:],
    out: u8[>..]&) -> i32 {
    if target.build.len == 0 {
        out.append(main_build);
        return 0;
    }
    let project = filesystem::open_root(options.project);
    if project < 0 {
        write_stderr(str("ERROR: project directory for target build ", target.build,
            ": native error ", -project, "; run incomplete.\n"));
        return 2;
    }
    let read = filesystem::read(project, target.build, out, MAX_BUILD_BYTES);
    let closed = filesystem::close_project(project);
    if read == filesystem::READ_LIMIT {
        write_stderr(str("ERROR: target build ", target.build, " exceeds ", MAX_BUILD_BYTES,
            " bytes; run incomplete.\n"));
        return 2;
    }
    if read != 0 {
        write_stderr(str("ERROR: cannot read target build ", target.build, ": native error ",
            -read, "; run incomplete.\n"));
        return 2;
    }
    if closed != 0 {
        write_stderr(str("ERROR: project directory release for target build ", target.build,
            ": native error ", -closed, "; run incomplete.\n"));
        return 2;
    }
    return 0;
}

// Write the sentinel-owned pair under the project lock, then rely on the caller to unlink it
// immediately after the build process returns.
fn stage_ephemeral(options: arguments::Options&, output: generation::Output&, target: Target,
    build_source: const u8[:]) -> i32 {
    let project = filesystem::open_root(options.project);
    if project < 0 {
        write_stderr(str("ERROR: project directory for target ", target_label(target),
            ": native error ", -project, "; run incomplete.\n"));
        return 2;
    }
    var status: i32 = 0;
    if build_source.len == 0 {
        // A pure-Goose target after a native target must never link the previous sidecar.
        let removed = staging::unlink_ephemeral(project, BUILDER_SIDECAR);
        if removed != 0 {
            write_stderr(str("ERROR: cannot remove stale ", BUILDER_SIDECAR, " for target ",
                target_label(target), ": native error ", -removed, ephemeral_cause(removed),
                "; configure a target build or remove the file.\nRun incomplete.\n"));
            status = 2;
        }
    }
    if status == 0 {
        let written = staging::write_ephemeral(project, RUNNER_ENTRY, output.source[..]);
        if written != 0 {
            write_stderr(str("ERROR: cannot write ", RUNNER_ENTRY, " for target ",
                target_label(target), ": native error ", -written, ephemeral_cause(written),
                "; run incomplete.\n"));
            status = 2;
        }
    }
    if status == 0 && build_source.len > 0 {
        var sidecar: u8[>..] = [];
        sidecar.append(EPHEMERAL_SENTINEL);
        sidecar.append(build_source);
        let written = staging::write_ephemeral(project, BUILDER_SIDECAR, sidecar[..]);
        if written != 0 {
            write_stderr(str("ERROR: cannot write ", BUILDER_SIDECAR, " for target ",
                target_label(target), ": native error ", -written, ephemeral_cause(written),
                "; run incomplete.\n"));
            status = 2;
        }
    }
    if status != 0 {
        // The primary refusal already names the cause; cleanup is best-effort from here.
        staging::unlink_ephemeral(project, RUNNER_ENTRY);
        staging::unlink_ephemeral(project, BUILDER_SIDECAR);
    }
    let closed = filesystem::close_project(project);
    if closed != 0 && status == 0 {
        write_stderr(str("ERROR: project directory release for target ", target_label(target),
            ": native error ", -closed, "; run incomplete.\n"));
        status = 2;
    }
    return status;
}

// Both files are ours by sentinel, so a foreign file is refused instead of removed.
fn remove_pair(project: i32, target: Target) -> i32 {
    var status: i32 = 0;
    let runner = staging::unlink_ephemeral(project, RUNNER_ENTRY);
    if runner != 0 {
        write_stderr(str("ERROR: cannot remove ", RUNNER_ENTRY, " for target ",
            target_label(target), ": native error ", -runner, "; run incomplete.\n"));
        status = 2;
    }
    let sidecar = staging::unlink_ephemeral(project, BUILDER_SIDECAR);
    if sidecar != 0 {
        write_stderr(str("ERROR: cannot remove ", BUILDER_SIDECAR, " for target ",
            target_label(target), ": native error ", -sidecar, "; run incomplete.\n"));
        status = 2;
    }
    return status;
}

// --keep-generated owns the staged pair; otherwise a failure before the compiler starts must
// still leave the project tree clean.
fn discard_staged(options: arguments::Options&, target: Target) -> i32 {
    if options.keep_generated {
        return 0;
    }
    return unlink_ephemeral(options, target);
}

fn ephemeral_cause(error: i32) -> const u8[:] {
    if error == -17 {
        return ": the existing path is not a sentinel-owned regular file; move it aside or delete it";
    }
    if error == -62 {
        return ": the path is a symlink; ephemeral files must be regular files";
    }
    if error == -22 {
        return ": the path is a hardlink or special file; expected a single-link regular file";
    }
    if error == -24 {
        return ": too many active ephemeral files; rerun without --keep-generated";
    }
    return "";
}

fn unlink_ephemeral(options: arguments::Options&, target: Target) -> i32 {
    let project = filesystem::open_root(options.project);
    if project < 0 {
        write_stderr(str("ERROR: project directory for ephemeral cleanup of target ",
            target_label(target), ": native error ", -project, "; run incomplete.\n"));
        return 2;
    }
    let status = remove_pair(project, target);
    let closed = filesystem::close_project(project);
    if closed != 0 {
        write_stderr(str("ERROR: project directory release after ephemeral cleanup: native error ",
            -closed, "; run incomplete.\n"));
        return 2;
    }
    return status;
}

fn coverage_environment(options: arguments::Options&, execution: Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan, cc_path: u8[>..]&,
    entries: const u8[:][>..]&, storage: u8[>..]&, build_coverage: bool&) -> i32 {
    if !collector.config.enabled {
        return 0;
    }
    let target = execution.target;
    if plan.cancel_signal > 0 {
        coverage::fail_plan(collector, plan, target_label(target),
            coverage::TargetStatus.Failed, plan.error);
        write_stderr(str("ERROR: coverage probe for target ", target_label(target),
            " was cancelled; run incomplete.\n"));
        discard_staged(options, target);
        return 128 + plan.cancel_signal;
    }
    if !plan.ready {
        coverage::fail_plan(collector, plan, target_label(target),
            coverage::TargetStatus.Failed, plan.error);
    } else if coverage::build_environment(plan, entries, storage) {
        build_coverage = true;
        cc_path.append(plan.wrapper[..]);
    } else {
        coverage::fail_plan(collector, plan, target_label(target),
            coverage::TargetStatus.Failed, "coverage build environment is unavailable");
        plan.ready = false;
    }
    return 0;
}

fn prepare_cache(options: arguments::Options&, execution: Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan, build_coverage: bool,
    compiler_home: u8[>..]&) -> i32 {
    let target = execution.target;
    if !build::cache_home(compiler_home, execution.workspace, execution.key, options.profile,
        build_coverage) {
        write_stderr("ERROR: compiler cache path exceeds 4095 bytes; run incomplete.\n");
        record_cache_failure(collector, plan, target, "compiler cache path exceeds 4095 bytes");
        discard_staged(options, target);
        return 2;
    }
    let workspace_dirs = staging::prepare_dirs(execution.workspace, execution.key,
        arguments::profile_name(options.profile), build_coverage);
    if workspace_dirs != 0 {
        write_stderr(str("ERROR: workspace cache directory creation: ", -workspace_dirs,
            " for target ", target_label(target), "; check --cache-root and directory permissions. ",
            "Run incomplete.\n"));
        record_cache_failure(collector, plan, target, "cannot create the workspace cache directories");
        discard_staged(options, target);
        return 2;
    }
    return 0;
}

fn build_and_execute(options: arguments::Options&, execution: Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan) -> Result {
    let target = execution.target;
    var cc_path: u8[>..] = [];
    var build_storage: u8[>..] = [];
    var build_entries: const u8[:][>..] = [];
    var build_coverage = false;
    let coverage_status = coverage_environment(options, execution, collector, plan, cc_path,
        build_entries, build_storage, build_coverage);
    if coverage_status != 0 {
        return Result {
            status: coverage_status,
            continue_allowed: false,
        };
    }
    var compiler_home: u8[>..] = [];
    if prepare_cache(options, execution, collector, plan, build_coverage, compiler_home) != 0 {
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    if options.keep_generated {
        // Keep both the normal and the signal path from removing the pair the user asked for.
        staging::keep_ephemeral();
    }
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, options.compiler, RUNNER_ENTRY, execution.binary_path,
        options.profile, build::Config {
            offline: options.offline,
            cc: cc_path[..],
        });
    let build_limits = process::Limits {
        deadline_ms: options.compile_timeout_seconds * 1000,
        ..
    };
    let built = if build_coverage {
        process::run_with_environment(argv, options.project, compiler_home[..], build_entries[..],
            build_limits)
    } else {
        process::run_with_goose_home(argv, options.project, compiler_home[..], build_limits)
    };
    var status = stage_status(built, false);
    if options.keep_generated {
        write_stderr(str("keep-generated: ", options.project, "/", RUNNER_ENTRY, "\n"));
    } else {
        // Cleanup runs for success, compile error, timeout, and cancellation alike. It never
        // masks a more severe build status.
        let cleanup = unlink_ephemeral(options, target);
        if cleanup != 0 && status == 0 {
            status = 2;
        }
    }
    if status != 0 {
        if collector.config.enabled && plan.ready {
            coverage::fail_plan(collector, plan, target_label(target),
                coverage::TargetStatus.Failed, "compilation failed");
        }
        diagnose("compilation", target, built);
        return Result {
            status: status,
            continue_allowed: process_clean(built),
        };
    }
    return execute_target(options, execution, collector, plan, compiler_home[..]);
}

fn execute_target(options: arguments::Options&, execution: Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan,
    compiler_home: const u8[:]) -> Result {
    let target = execution.target;
    let execute: const u8[:][2] = [execution.binary_path, "--goosetest-completion"];
    var test_storage: u8[>..] = [];
    var test_entries: const u8[:][>..] = [];
    var test_coverage = false;
    if collector.config.enabled && plan.ready {
        if coverage::test_environment(plan, test_entries, test_storage) {
            test_coverage = true;
        } else {
            coverage::fail_plan(collector, plan, target_label(target),
                coverage::TargetStatus.Failed, "coverage test environment is unavailable");
            plan.ready = false;
        }
    }
    let run_limits = process::Limits {
        deadline_ms: options.run_timeout_seconds * 1000,
        ..
    };
    let ran = if test_coverage {
        process::run_with_environment(execute, options.project, "", test_entries[..], run_limits)
    } else {
        process::run(execute, options.project, run_limits)
    };
    let result = stage_status(ran, true);
    var outcome = Result {
        status: result,
        continue_allowed: true,
    };
    if result == 0 || result == 1 {
        outcome = record_completion(execution.completion_path, target, result);
    } else {
        diagnose("execution", target, ran);
        outcome.continue_allowed = process_clean(ran);
    }
    if collector.config.enabled && test_coverage {
        coverage::collect(collector, plan, compiler_home, run_end(ran, outcome.status), run_limits);
    }
    return outcome;
}

// Coverage reports partial data against the same final status the CLI target summary uses.
fn run_end(result: process::ProcessResult, status: i32) -> coverage::RunEnd {
    if result.outcome == process::Outcome.Cancelled || status >= 128 {
        return coverage::RunEnd.Cancelled;
    }
    if result.outcome == process::Outcome.Deadline {
        return coverage::RunEnd.Deadline;
    }
    if status == 2 {
        return coverage::RunEnd.Failed;
    }
    return coverage::RunEnd.Completed;
}

fn record_completion(path: const u8[:], target: Target, result: i32) -> Result {
    if staging::completion_file(path, result) != 0 {
        write_stderr(str("ERROR: execution for target ", target_label(target),
            " ended without matching completion record; run incomplete.\n"));
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    return Result {
        status: result,
        continue_allowed: true,
    };
}

fn process_clean(result: process::ProcessResult) -> bool {
    return result.outcome != process::Outcome.Cancelled && result.cleanup_error == 0 &&
    (result.pid <= 0 || result.reaped);
}

fn stage_status(result: process::ProcessResult, execution: bool) -> i32 {
    if result.outcome == process::Outcome.Cancelled {
        return (128 + result.signal)as i32;
    }
    if result.cleanup_error != 0 || (result.pid > 0 && !result.reaped) {
        return 2;
    }
    if result.outcome != process::Outcome.Exited {
        return 2;
    }
    if result.exit_code == 0 || (execution && result.exit_code == 1) {
        return result.exit_code as i32;
    }
    return 2;
}

fn diagnose(stage: const u8[:], target: Target, result: process::ProcessResult) {
    if result.outcome == process::Outcome.Deadline {
        write_stderr(str("ERROR: ", stage, " for target ", target_label(target),
            " exceeded its deadline; run incomplete.\n"));
    } else {
        write_stderr(str("ERROR: ", stage, " for target ", target_label(target), " failed; exit=",
            result.exit_code, " signal=", result.signal, " native_error=", result.native_error,
            " cleanup_error=", result.cleanup_error, "; run incomplete.\n"));
    }
}
