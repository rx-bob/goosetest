// Sequential build/run policy holds exclusive artifact ownership through child cleanup.
namespace command;

import os;
import std;

import src.arguments;
import src.coverage.collect;
import src.coverage.collector;
import src.discovery.manifest;
import src.discovery.mirror;
import src.execution.build;
import src.generation.artifacts;
import src.generation.model;
import src.generation.runner;
import src.platform.filesystem;
import src.platform.process;
import src.platform.staging;

struct Target {
    name: const u8[:],
    entry: const u8[:],
}

struct Result {
    status: i32,
    continue_allowed: bool,
}

struct Execution {
    target: Target,
    binary_path: const u8[:],
    completion_path: const u8[:],
    fd: i32,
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

fn run_locked(options: arguments::Options&, manifest: discovery::Manifest&, audit: discovery::MirrorAudit&,
    target: Target, fd: i32, collector: coverage::Collector&) -> Result {
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    generate(options, output, manifest, audit);
    if generation::status(output) != 0 {
        write_stderr(str("ERROR: generation: ", output.error, "\nRun incomplete; no tests executed.\n"));
        record_stage_failure(collector, target, "test generation failed");
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    return materialize(options, output, fd, target, collector);
}

// The legacy root still owns setup and teardown until target hooks are configured, so the
// generator only needs the completion record that the root's executable writes.
fn generate(options: arguments::Options&, output: generation::Output&, manifest: discovery::Manifest&,
    audit: discovery::MirrorAudit&) {
    var packages: generation::PackageImport[>..] = [];
    generation::generate(output, manifest, audit, generation::RootSpec {
            packages: packages,
            completion_path: completion_record_path(manifest),
        }, arguments::selection_options(options), options.fail_fast);
}

fn completion_record_path(manifest: discovery::Manifest&) -> u8[>..] {
    let target = discovery::manifest_text(manifest, manifest.target_name);
    if target.len == 0 {
        return "goosetest_generated/completion";
    }
    return str("goosetest_generated/", target, "/completion");
}

fn materialize(options: arguments::Options&, output: generation::Output&, fd: i32, target: Target,
    collector: coverage::Collector&) -> Result {
    let published = artifacts::publish(fd, output, target.name);
    if published != 0 {
        write_stderr(str("ERROR: artifact publication for target ", target_label(target), ": ",
            published, "\nRun incomplete.\n"));
        record_stage_failure(collector, target, "artifact publication failed");
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    let binary_path: u8[>..] = if target.name.len == 0 {
        "tests"
    } else {
        str(target.name, "/tests")
    };
    let completion_path: u8[>..] = if target.name.len == 0 {
        "completion"
    } else {
        str(target.name, "/completion")
    };
    let reset = staging::reset(fd, binary_path, completion_path);
    if reset != 0 {
        write_stderr(str("ERROR: stale execution artifact removal for target ", target_label(target), ": ",
            reset, "\nRun incomplete.\n"));
        record_stage_failure(collector, target, "stale execution artifact removal failed");
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    var plan = coverage::TargetPlan {
        ..
    };
    if collector.config.enabled {
        var workspace: u8[>..] = [];
        let workspace_fd = staging::workspace(options.project, options.cache_root, workspace);
        if workspace_fd < 0 {
            write_stderr(str("ERROR: workspace cache for coverage target ", target_label(target),
                ": native error ", -workspace_fd, "; run incomplete.\n"));
            record_stage_failure(collector, target, "cannot resolve the coverage workspace");
            return Result {
                status: 2,
                continue_allowed: true,
            };
        }
        filesystem::close_project(workspace_fd);
        var coverage_binary: u8[>..] = [];
        if options.project.len > 0 && options.project != "." {
            coverage_binary.append(options.project);
            coverage_binary.push('/');
        }
        coverage_binary.append("goosetest_generated/");
        coverage_binary.append(binary_path);
        plan = coverage::prepare(collector, options, workspace[..], target.name, target.entry,
            coverage_binary[..]);
    }
    return build_and_execute(options, Execution {
            target: target,
            binary_path: binary_path[..],
            completion_path: completion_path[..],
            fd: fd
        }, collector, plan);
}

fn build_and_execute(options: arguments::Options&, execution: Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan) -> Result {
    let target = execution.target;
    let output_path = str("./goosetest_generated/", execution.binary_path);
    var cc_path: u8[>..] = [];
    var build_storage: u8[>..] = [];
    var build_entries: const u8[:][>..] = [];
    var build_coverage = false;
    if collector.config.enabled {
        if plan.cancel_signal > 0 {
            coverage::fail_plan(collector, plan, target_label(target),
                coverage::TargetStatus.Failed, plan.error);
            write_stderr(str("ERROR: coverage probe for target ", target_label(target),
                " was cancelled; run incomplete.\n"));
            return Result {
                status: 128 + plan.cancel_signal,
                continue_allowed: false,
            };
        }
        if !plan.ready {
            coverage::fail_plan(collector, plan, target_label(target),
                coverage::TargetStatus.Failed, plan.error);
        } else if coverage::build_environment(plan, build_entries, build_storage) {
            build_coverage = true;
            cc_path.append(plan.wrapper[..]);
        } else {
            coverage::fail_plan(collector, plan, target_label(target),
                coverage::TargetStatus.Failed, "coverage build environment is unavailable");
            plan.ready = false;
        }
    }
    // The cache partition follows the actual instrumentation decision: a run whose coverage
    // plan is not ready builds plain objects into the plain partition, so instrumented and
    // plain objects are only separated when instrumentation really happened.
    let cache_key: const u8[:] = if target.name.len == 0 {
        "default"
    } else {
        target.name
    };
    var workspace: u8[>..] = [];
    let workspace_fd = staging::workspace(options.project, options.cache_root, workspace);
    if workspace_fd < 0 {
        write_stderr(str("ERROR: workspace cache for project ", options.project, ": native error ",
            -workspace_fd, "; check --cache-root, GOOSETEST_CACHE, XDG_CACHE_HOME and directory ",
            "permissions. Run incomplete.\n"));
        record_cache_failure(collector, plan, target, "cannot resolve the workspace cache");
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    var compiler_home: u8[>..] = [];
    if !build::cache_home(compiler_home, workspace[..], cache_key, options.profile, build_coverage) {
        filesystem::close_project(workspace_fd);
        write_stderr("ERROR: compiler cache path exceeds 4095 bytes; run incomplete.\n");
        record_cache_failure(collector, plan, target, "compiler cache path exceeds 4095 bytes");
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    let workspace_dirs = staging::prepare_dirs(workspace[..], cache_key,
        arguments::profile_name(options.profile), build_coverage);
    if workspace_dirs != 0 {
        filesystem::close_project(workspace_fd);
        write_stderr(str("ERROR: workspace cache directory creation: ", -workspace_dirs,
            " for target ", target_label(target), "; check --cache-root and directory permissions. ",
            "Run incomplete.\n"));
        record_cache_failure(collector, plan, target, "cannot create the workspace cache directories");
        return Result {
            status: 2,
            continue_allowed: true,
        };
    }
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, options.compiler, target.entry, output_path, options.profile,
        build::Config {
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
    let workspace_closed = filesystem::close_project(workspace_fd);
    if workspace_closed != 0 {
        if status == 0 {
            write_stderr(str("ERROR: workspace lock release for target ", target_label(target),
                ": native error ", -workspace_closed, "; run incomplete.\n"));
            record_cache_failure(collector, plan, target, "cannot release the workspace lock");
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
    let execute_path = str("./goosetest_generated/", execution.binary_path);
    let execute: const u8[:][2] = [execute_path, "--goosetest-completion"];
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
        outcome = record_completion(execution.fd, execution.completion_path, target, result);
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

fn record_completion(fd: i32, completion_path: const u8[:], target: Target, result: i32) -> Result {
    if staging::completion_at(fd, completion_path, result) != 0 {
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

fn target_label(target: Target) -> const u8[:] {
    if target.name.len == 0 {
        return "default";
    }
    return target.name;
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
