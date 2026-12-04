// Build, stage, and execute one target from the resolved runner spec.
namespace pipeline;

import os;
import std;

import src.arguments;
import src.coverage.collector;
import src.discovery.manifest;
import src.discovery.mirror;
import src.execution.build;
import src.execution.command;
import src.execution.outcome;
import src.generation.model;
import src.platform.filesystem;
import src.platform.process;
import src.platform.staging;

fn run_locked(options: arguments::Options&, mirror: command::MirrorInputs,
    configuration: config::Configuration&, target_index: i64, target: command::Target,
    collector: coverage::Collector&) -> command::Result {
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    var imported: project_imports::Package[>..] = [];
    var texts: u8[>..] = [];
    var main_build: u8[>..] = [];
    var packages: generation::PackageImport[>..] = [];
    var runtime: u8[>..] = [];
    var diagnostic: u8[>..] = [];
    var buffers = command::SpecBuffers {
        imported: imported,
        texts: texts,
        main_build: main_build,
        packages: packages,
        runtime: runtime,
        diagnostic: diagnostic,
    };
    var completion: u8[>..] = [];
    completion = command::completion_path(target);
    var spec = command::runner_spec(options, configuration, target_index, target, output, buffers);
    spec.completion_path = completion[..];
    if output.error.len == 0 {
        generation::generate(output, mirror.manifest, mirror.audit, spec,
            arguments::selection_options(options), options.fail_fast);
    }
    if generation::status(output) != 0 {
        write_stderr(str("ERROR: generation: ", output.error, "\nRun incomplete; no tests executed.\n"));
        outcome::record_stage_failure(collector, target, "test generation failed");
        return command::Result {
            status: 2,
            continue_allowed: true,
        };
    }
    var test_roots: const u8[:][>..] = [];
    if configuration.configured {
        let selected = configuration.targets[target_index];
        for i in selected.root_start..selected.root_start + selected.root_count {
            test_roots.push(config::text_value(configuration, configuration.roots[i].path));
        }
    }
    return materialize(options, output, target, buffers.main_build[..], test_roots[..], collector);
}

// Prepare the target cache directory, open it, and clear stale binary/completion records.
fn prepare_workspace(options: arguments::Options&, target: command::Target,
    collector: coverage::Collector&) -> i32 {
    let key = command::target_key(target);
    let prepared = staging::prepare_dirs(target.workspace, key,
        arguments::profile_name(options.profile), false);
    if prepared != 0 {
        write_stderr(str("ERROR: workspace target directory for target ", command::target_label(target),
            ": native error ", -prepared, "; check --cache-root and directory permissions. ",
            "Run incomplete.\n"));
        outcome::record_stage_failure(collector, target, "cannot create the workspace target directory");
        return 2;
    }
    var target_dir: u8[>..] = [];
    target_dir = str(target.workspace, "/", key);
    let directory = filesystem::open_project(target_dir[..]);
    if directory < 0 {
        write_stderr(str("ERROR: workspace target directory for target ", command::target_label(target),
            ": native error ", -directory, "; run incomplete.\n"));
        outcome::record_stage_failure(collector, target, "cannot open the workspace target directory");
        return 2;
    }
    let binary_reset = staging::reset_file(directory, command::STALE_BINARY);
    let completion_reset = staging::reset_file(directory, command::COMPLETION_RECORD);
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
            command::target_label(target), ": native error ", -error, "; run incomplete.\n"));
        outcome::record_stage_failure(collector, target, "stale execution artifact removal failed");
        return 2;
    }
    return 0;
}

fn materialize(options: arguments::Options&, output: generation::Output&, target: command::Target,
    main_build: const u8[:], test_roots: const u8[:][:], collector: coverage::Collector&) -> command::Result {
    let key = command::target_key(target);
    if prepare_workspace(options, target, collector) != 0 {
        return command::Result {
            status: 2,
            continue_allowed: true,
        };
    }
    var build_source: u8[>..] = [];
    let build_status = build_input(options, target, main_build, build_source);
    if build_status != 0 {
        outcome::record_stage_failure(collector, target, "cannot read the target build sidecar");
        return command::Result {
            status: build_status,
            continue_allowed: true,
        };
    }
    let staged = stage_ephemeral(options, output, target, build_source[..]);
    if staged != 0 {
        outcome::record_stage_failure(collector, target, "cannot write the ephemeral runner");
        return command::Result {
            status: staged,
            continue_allowed: true,
        };
    }
    var plan = coverage::TargetPlan {
        ..
    };
    var binary_path: u8[>..] = [];
    binary_path = str(target.workspace, "/", key, "/", command::STALE_BINARY);
    var completion: u8[>..] = [];
    completion = str(target.workspace, "/", key, "/", command::COMPLETION_RECORD);
    if collector.config.enabled {
        plan = coverage::prepare(collector, options, target.workspace, key, command::RUNNER_ENTRY,
            binary_path[..]);
        plan.runner_imports = output.source[..output.preamble_bytes];
        plan.test_roots = test_roots;
    }
    return build_and_execute(options, command::Execution {
            target: target,
            key: key,
            workspace: target.workspace,
            binary_path: binary_path[..],
            completion_path: completion[..],
        }, collector, plan);
}

// A configured build sidecar wins over main.build; either way the sidecar is mirrored with
// the ephemeral sentinel so staging only ever owns and removes its own file.
fn build_input(options: arguments::Options&, target: command::Target, main_build: const u8[:],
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
    let read = filesystem::read(project, target.build, out, command::MAX_BUILD_BYTES);
    let closed = filesystem::close_project(project);
    if read == filesystem::READ_LIMIT {
        write_stderr(str("ERROR: target build ", target.build, " exceeds ", command::MAX_BUILD_BYTES,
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
fn stage_ephemeral(options: arguments::Options&, output: generation::Output&, target: command::Target,
    build_source: const u8[:]) -> i32 {
    let project = filesystem::open_root(options.project);
    if project < 0 {
        write_stderr(str("ERROR: project directory for target ", command::target_label(target),
            ": native error ", -project, "; run incomplete.\n"));
        return 2;
    }
    var status: i32 = 0;
    if build_source.len == 0 {
        // A pure-Goose target after a native target must never link the previous sidecar.
        let removed = staging::unlink_ephemeral(project, command::BUILDER_SIDECAR);
        if removed != 0 {
            write_stderr(str("ERROR: cannot remove stale ", command::BUILDER_SIDECAR, " for target ",
                command::target_label(target), ": native error ", -removed, outcome::ephemeral_cause(removed),
                "; configure a target build or remove the file.\nRun incomplete.\n"));
            status = 2;
        }
    }
    if status == 0 {
        let written = staging::write_ephemeral(project, command::RUNNER_ENTRY, output.source[..]);
        if written != 0 {
            write_stderr(str("ERROR: cannot write ", command::RUNNER_ENTRY, " for target ",
                command::target_label(target), ": native error ", -written, outcome::ephemeral_cause(written),
                "; run incomplete.\n"));
            status = 2;
        }
    }
    if status == 0 && build_source.len > 0 {
        var sidecar: u8[>..] = [];
        sidecar.append(command::EPHEMERAL_SENTINEL);
        sidecar.append(build_source);
        let written = staging::write_ephemeral(project, command::BUILDER_SIDECAR, sidecar[..]);
        if written != 0 {
            write_stderr(str("ERROR: cannot write ", command::BUILDER_SIDECAR, " for target ",
                command::target_label(target), ": native error ", -written, outcome::ephemeral_cause(written),
                "; run incomplete.\n"));
            status = 2;
        }
    }
    if status != 0 {
        // The primary refusal already names the cause; cleanup is best-effort from here.
        staging::unlink_ephemeral(project, command::RUNNER_ENTRY);
        staging::unlink_ephemeral(project, command::BUILDER_SIDECAR);
    }
    let closed = filesystem::close_project(project);
    if closed != 0 && status == 0 {
        write_stderr(str("ERROR: project directory release for target ", command::target_label(target),
            ": native error ", -closed, "; run incomplete.\n"));
        status = 2;
    }
    return status;
}

// Both files are ours by sentinel, so a foreign file is refused instead of removed.
fn remove_pair(project: i32, target: command::Target) -> i32 {
    var status: i32 = 0;
    let runner = staging::unlink_ephemeral(project, command::RUNNER_ENTRY);
    if runner != 0 {
        write_stderr(str("ERROR: cannot remove ", command::RUNNER_ENTRY, " for target ",
            command::target_label(target), ": native error ", -runner, "; run incomplete.\n"));
        status = 2;
    }
    let sidecar = staging::unlink_ephemeral(project, command::BUILDER_SIDECAR);
    if sidecar != 0 {
        write_stderr(str("ERROR: cannot remove ", command::BUILDER_SIDECAR, " for target ",
            command::target_label(target), ": native error ", -sidecar, "; run incomplete.\n"));
        status = 2;
    }
    return status;
}

// --keep-generated owns the staged pair; otherwise a failure before the compiler starts must
// still leave the project tree clean.
fn discard_staged(options: arguments::Options&, target: command::Target) -> i32 {
    if options.keep_generated {
        return 0;
    }
    return unlink_ephemeral(options, target);
}

fn unlink_ephemeral(options: arguments::Options&, target: command::Target) -> i32 {
    let project = filesystem::open_root(options.project);
    if project < 0 {
        write_stderr(str("ERROR: project directory for ephemeral cleanup of target ",
            command::target_label(target), ": native error ", -project, "; run incomplete.\n"));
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

// Build inputs filled by coverage::build_environment and consumed by the compiler launch.
struct BuildEnvironment {
    cc_path: u8[>..]&,
    entries: const u8[:][>..]&,
    storage: u8[>..]&,
    coverage: bool&,
}

fn coverage_environment(options: arguments::Options&, execution: command::Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan,
    environment: BuildEnvironment) -> i32 {
    if !collector.config.enabled {
        return 0;
    }
    let target = execution.target;
    if plan.cancel_signal > 0 {
        coverage::fail_plan(collector, plan, command::target_label(target),
            coverage::TargetStatus.Failed, plan.error);
        write_stderr(str("ERROR: coverage probe for target ", command::target_label(target),
            " was cancelled; run incomplete.\n"));
        discard_staged(options, target);
        return 128 + plan.cancel_signal;
    }
    if !plan.ready {
        coverage::fail_plan(collector, plan, command::target_label(target),
            coverage::TargetStatus.Failed, plan.error);
    } else if coverage::build_environment(plan, environment.entries, environment.storage) {
        environment.coverage = true;
        environment.cc_path.append(plan.wrapper[..]);
    } else {
        coverage::fail_plan(collector, plan, command::target_label(target),
            coverage::TargetStatus.Failed, "coverage build environment is unavailable");
        plan.ready = false;
    }
    return 0;
}

fn prepare_cache(options: arguments::Options&, execution: command::Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan, build_coverage: bool,
    compiler_home: u8[>..]&) -> i32 {
    let target = execution.target;
    if !build::cache_home(compiler_home, execution.workspace, execution.key, options.profile,
        build_coverage) {
        write_stderr("ERROR: compiler cache path exceeds 4095 bytes; run incomplete.\n");
        outcome::record_cache_failure(collector, plan, target, "compiler cache path exceeds 4095 bytes");
        discard_staged(options, target);
        return 2;
    }
    let workspace_dirs = staging::prepare_dirs(execution.workspace, execution.key,
        arguments::profile_name(options.profile), build_coverage);
    if workspace_dirs != 0 {
        write_stderr(str("ERROR: workspace cache directory creation: ", -workspace_dirs,
            " for target ", command::target_label(target), "; check --cache-root and directory permissions. ",
            "Run incomplete.\n"));
        outcome::record_cache_failure(collector, plan, target, "cannot create the workspace cache directories");
        discard_staged(options, target);
        return 2;
    }
    return 0;
}

fn build_and_execute(options: arguments::Options&, execution: command::Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan) -> command::Result {
    let target = execution.target;
    var cc_path: u8[>..] = [];
    var build_storage: u8[>..] = [];
    var build_entries: const u8[:][>..] = [];
    var build_coverage = false;
    let coverage_status = coverage_environment(options, execution, collector, plan,
        BuildEnvironment {
            cc_path: cc_path,
            entries: build_entries,
            storage: build_storage,
            coverage: build_coverage,
        });
    if coverage_status != 0 {
        return command::Result {
            status: coverage_status,
            continue_allowed: false,
        };
    }
    var compiler_home: u8[>..] = [];
    if prepare_cache(options, execution, collector, plan, build_coverage, compiler_home) != 0 {
        return command::Result {
            status: 2,
            continue_allowed: true,
        };
    }
    if options.keep_generated {
        // Keep both the normal and the signal path from removing the pair the user asked for.
        staging::keep_ephemeral();
    }
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, options.compiler, command::RUNNER_ENTRY, execution.binary_path,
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
    var status = outcome::stage_status(built, false);
    if options.keep_generated {
        write_stderr(str("keep-generated: ", options.project, "/", command::RUNNER_ENTRY, "\n"));
    } else {
        // Preserve the build status if cleanup also fails.
        let cleanup = unlink_ephemeral(options, target);
        if cleanup != 0 && status == 0 {
            status = 2;
        }
    }
    if status != 0 {
        if collector.config.enabled && plan.ready {
            coverage::fail_plan(collector, plan, command::target_label(target),
                coverage::TargetStatus.Failed, "compilation failed");
        }
        outcome::diagnose("compilation", target, built);
        return command::Result {
            status: status,
            continue_allowed: outcome::process_clean(built),
        };
    }
    return execute_target(options, execution, collector, plan, compiler_home[..]);
}

fn execute_target(options: arguments::Options&, execution: command::Execution,
    collector: coverage::Collector&, plan: coverage::TargetPlan,
    compiler_home: const u8[:]) -> command::Result {
    let target = execution.target;
    let execute: const u8[:][2] = [execution.binary_path, "--goosetest-completion"];
    var test_storage: u8[>..] = [];
    var test_entries: const u8[:][>..] = [];
    var test_coverage = false;
    if collector.config.enabled && plan.ready {
        if coverage::test_environment(plan, test_entries, test_storage) {
            test_coverage = true;
        } else {
            coverage::fail_plan(collector, plan, command::target_label(target),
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
    let result = outcome::stage_status(ran, true);
    var outcome = command::Result {
        status: result,
        continue_allowed: true,
    };
    if result == 0 || result == 1 {
        outcome = outcome::record_completion(execution.completion_path, target, result);
    } else {
        outcome::diagnose("execution", target, ran);
        outcome.continue_allowed = outcome::process_clean(ran);
    }
    if collector.config.enabled && test_coverage {
        coverage::collect(collector, plan, compiler_home, outcome::run_end(ran, outcome.status), run_limits);
    }
    return outcome;
}

// Coverage reports partial data against the same final status the CLI target summary uses.
