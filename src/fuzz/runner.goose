// LibFuzzer and honggfuzz orchestration reusing goosetest's workspace cache and ephemeral staging.
namespace fuzz;

import os;
import std;

import src.arguments;
import src.config.model;
import src.discovery.manifest;
import src.discovery.mirror;
import src.discovery.selection;
import src.execution.command;
import src.execution.outcome;
import src.execution.pipeline;
import src.execution.targets;
import src.fuzz.engine;
import src.fuzz.generate;
import src.fuzz.honggfuzz;
import src.generation.model;
import src.platform.coverage_io;
import src.platform.filesystem;
import src.platform.process;
import src.platform.staging;

struct Directories {
    root: u8[>..]&,
    corpus: u8[>..]&,
    artifacts: u8[>..]&,
    goose_home: u8[>..]&,
}

struct CaseTarget {
    configuration: config::Configuration&,
    manifest: discovery::Manifest&,
    target_index: i64,
    target: command::Target,
    case_index: i64,
}

struct BuildPlan {
    resolved: fuzz_engine::Plan&,
    wrapper: const u8[:],
    fuzz_root: const u8[:],
    driver: const u8[:],
    header: const u8[:],
    binary: const u8[:],
    goose_home: const u8[:],
}

fn case_directory_name(manifest: discovery::Manifest&, case_index: i64) -> u8[>..] {
    let entry = manifest.cases[case_index];
    let suite = manifest.suites[entry.suite_index];
    return str(discovery::manifest_text(manifest, suite.namespace_name), "__",
        discovery::manifest_text(manifest, entry.name));
}

fn prepare_case_root(
    target: command::Target, manifest: discovery::Manifest&, case_index: i64, root: u8[>..]&
) -> i32 {
    let key = command::target_key(target);
    let case_dir = case_directory_name(manifest, case_index);
    root.append(str(target.workspace, "/fuzz/", key, "/", case_dir));
    if staging::ensure_dir(root[..]) != 0 {
        write_stderr("ERROR: cannot create fuzz workspace directory; check permissions and paths.\n");
        return 2;
    }
    return 0;
}

fn prepare_engine_dirs(
    options: arguments::Options&, target: command::Target, resolved: fuzz_engine::Plan&,
    dirs: Directories
) -> i32 {
    let key = command::target_key(target);
    let cache_mode = fuzz_engine::cache_partition(resolved.engine, resolved.family,
        options.no_sanitizers);
    dirs.goose_home.append(str(target.workspace, "/goose_home/", key, "/", cache_mode));
    if options.fuzz_corpus.len > 0 {
        dirs.corpus.append(options.fuzz_corpus);
    } else {
        dirs.corpus.append(str(dirs.root, "/corpus"));
    }
    if options.fuzz_artifacts.len > 0 {
        dirs.artifacts.append(options.fuzz_artifacts);
    } else {
        dirs.artifacts.append(str(dirs.root, "/artifacts"));
    }
    if staging::ensure_dir(dirs.goose_home[..]) != 0
        || ensure_user_dir(options.project, dirs.corpus[..]) != 0
        || ensure_user_dir(options.project, dirs.artifacts[..]) != 0 {
            write_stderr("ERROR: cannot create fuzz workspace directories; check permissions and paths.\n");
            return 2;
    }
    return 0;
}

fn ensure_user_dir(project: const u8[:], path: const u8[:]) -> i32 {
    if path.len == 0 {
        return -1;
    }
    if path[0] == '/' {
        return staging::ensure_dir(path);
    }
    var canonical: u8[>..] = [];
    if filesystem::canonical(project, canonical) != 0 {
        return -1;
    }
    return staging::ensure_dir(str(canonical, "/", path));
}

fn build_fuzzer(
    options: arguments::Options&, target: command::Target, plan: BuildPlan
) -> i32 {
    var env_entries: const u8[:][>..] = [];
    let e_flag = "GOOSETEST_FUZZ_CC=1";
    let e_engine = str("GOOSETEST_FUZZ_ENGINE=", fuzz_engine::engine_name(plan.resolved.engine));
    let e_cc = str("GOOSETEST_FUZZ_REAL_CC=", plan.resolved.compiler);
    let e_dir = str("GOOSETEST_FUZZ_DIR=", plan.fuzz_root);
    let e_drv = str("GOOSETEST_FUZZ_DRIVER=", plan.driver);
    let e_san: const u8[:] = if options.no_sanitizers {
        "GOOSETEST_FUZZ_SANITIZERS=0"
    } else {
        "GOOSETEST_FUZZ_SANITIZERS=1"
    };
    var e_hfuzz_cc: u8[>..] = [];
    env_entries.push(e_flag);
    env_entries.push(e_engine[..]);
    env_entries.push(e_cc[..]);
    env_entries.push(e_dir[..]);
    env_entries.push(e_drv[..]);
    env_entries.push(e_san);
    if plan.resolved.hfuzz_cc_path.len > 0 {
        e_hfuzz_cc = str("HFUZZ_CC_PATH=", plan.resolved.hfuzz_cc_path);
        env_entries.push(e_hfuzz_cc[..]);
    }
    var argv: const u8[:][>..] = [];
    argv.push(options.compiler);
    argv.push("build");
    argv.push(command::RUNNER_ENTRY);
    argv.push("--shared");
    argv.push("--header");
    argv.push(plan.header);
    argv.push("-g");
    argv.push("--no-bce");
    argv.push("--stack-reserve");
    argv.push("64M");
    argv.push("-DGS_ABORT_ON_FAIL");
    if options.offline {
        argv.push("--offline");
    }
    argv.push("--cc");
    argv.push(plan.wrapper);
    argv.push("-o");
    argv.push(plan.binary);
    let limits = process::Limits {
        deadline_ms: options.compile_timeout_seconds * 1000,
        ..
    };
    let built = process::run_with_environment(argv, options.project, plan.goose_home, env_entries[..],
        limits);
    var status = outcome::stage_status(built, false);
    if options.keep_generated {
        write_stderr(str("keep-generated: ", options.project, "/", command::RUNNER_ENTRY, "\n"));
    } else {
        let cleanup = pipeline::unlink_ephemeral(options, target);
        if cleanup != 0 && status == 0 {
            status = 2;
        }
    }
    if status != 0 {
        outcome::diagnose("fuzz compilation", target, built);
    }
    return status;
}

fn seed_dir_for(job: CaseTarget) -> u8[>..] {
    let entry = job.manifest.cases[job.case_index];
    let suite = job.manifest.suites[entry.suite_index];
    let suite_path = discovery::manifest_text(job.manifest, suite.path);
    let base = config::fuzz_seeds_for_suite(job.configuration, job.target_index, suite_path);
    return str(base, "/", discovery::manifest_text(job.manifest, suite.namespace_name),
        "/", discovery::manifest_text(job.manifest, entry.name));
}

fn run_libfuzzer_binary(
    options: arguments::Options&, identity: const u8[:], seed_dir: const u8[:],
    binary: const u8[:], corpus: const u8[:], artifacts: const u8[:]
) -> i32 {
    var argv: const u8[:][>..] = [];
    argv.push(binary);
    let prefix = str("-artifact_prefix=", artifacts, "/");
    argv.push(prefix[..]);
    var time_flag: u8[>..] = [];
    if options.fuzz_time_seconds > 0 {
        time_flag = str("-max_total_time=", options.fuzz_time_seconds);
        argv.push(time_flag[..]);
    }
    var runs_flag: u8[>..] = [];
    if options.fuzz_runs > 0 {
        runs_flag = str("-runs=", options.fuzz_runs);
        argv.push(runs_flag[..]);
    }
    argv.push(corpus);
    if seed_dir_exists(options.project, seed_dir) {
        argv.push(seed_dir);
    }
    var env_entries: const u8[:][>..] = [];
    if !options.no_sanitizers {
        env_entries.push("ASAN_OPTIONS=detect_leaks=1:abort_on_error=1:symbolize=1");
        env_entries.push("UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1");
    }
    let deadline_sec = fuzz_deadline_seconds(options);
    let limits = process::Limits {
        deadline_ms: deadline_sec * 1000,
        ..
    };
    let ran = process::run_with_environment(argv, options.project, "", env_entries[..], limits);
    return classify_fuzz_run(ran, identity, artifacts);
}

fn execute_fuzzer(
    options: arguments::Options&, resolved: fuzz_engine::Plan&, job: CaseTarget,
    binary: const u8[:], dirs: Directories
) -> i32 {
    let identity = discovery::manifest_text(job.manifest, job.manifest.cases[job.case_index].identity);
    let seed_dir = seed_dir_for(job);
    write_stdout(str("FUZZ ", identity, ": starting (", fuzz_engine::engine_name(resolved.engine),
        ", ", fuzz_engine::family_name(resolved.family), ")\n"));
    if resolved.engine == fuzz_engine::Engine.Honggfuzz {
        let work = str(dirs.root, "/hfuzz");
        let report = str(work, "/HONGGFUZZ.REPORT.TXT");
        return fuzz_honggfuzz::run(options, resolved.honggfuzz[..], identity,
            fuzz_honggfuzz::RunPaths {
                binary: binary,
                corpus: dirs.corpus[..],
                artifacts: dirs.artifacts[..],
                work: work[..],
                report: report[..],
                seed_dir: seed_dir[..],
            }, fuzz_deadline_seconds(options));
    }
    return run_libfuzzer_binary(options, identity, seed_dir[..], binary, dirs.corpus[..],
        dirs.artifacts[..]);
}

fn seed_dir_exists(project: const u8[:], relative: const u8[:]) -> bool {
    return fuzz_honggfuzz::has_seed_dir(project, relative);
}

fn fuzz_deadline_seconds(options: arguments::Options&) -> i64 {
    if options.run_timeout_seen {
        return options.run_timeout_seconds;
    }
    if options.fuzz_time_seconds > 0 {
        let padded = options.fuzz_time_seconds + 30;
        return if padded > 86400 {
            86400
        } else {
            padded
        };
    }
    return options.run_timeout_seconds;
}

fn classify_fuzz_run(
    ran: process::ProcessResult, identity: const u8[:], artifacts: const u8[:]
) -> i32 {
    if ran.outcome == process::Outcome.Exited && ran.exit_code == 0 {
        write_stdout(str("PASS FUZZ ", identity, "\n"));
        return 0;
    }
    if ran.outcome == process::Outcome.Cancelled {
        return 128 + (ran.signal as i32);
    }
    if ran.outcome == process::Outcome.Exited || ran.outcome == process::Outcome.Signaled {
        write_stderr(str("FAIL FUZZ ", identity, ": crash or assertion failure found; artifacts in ",
            artifacts, "\n"));
        return 1;
    }
    if ran.outcome == process::Outcome.Deadline {
        write_stderr(str("ERROR: fuzz execution for ", identity, " exceeded deadline.\n"));
        return 2;
    }
    write_stderr(str("ERROR: fuzz execution failed for ", identity, "\n"));
    return 2;
}

fn run_case(options: arguments::Options&, job: CaseTarget) -> i32 {
    var root: u8[>..] = [];
    if prepare_case_root(job.target, job.manifest, job.case_index, root) != 0 {
        return 2;
    }
    let probe_limits = process::Limits {
        deadline_ms: options.compile_timeout_seconds * 1000,
        ..
    };
    var resolved = fuzz_engine::resolve(fuzz_engine::Request {
        engine: options.fuzz_engine,
        fuzz_cc: options.fuzz_cc[..],
        project: options.project,
        scratch: root[..],
        limits: probe_limits,
    });
    if resolved.status != 0 {
        if resolved.error.len > 0 {
            write_stderr(str("ERROR: ", resolved.error, ".\n"));
        }
        return resolved.status;
    }
    var corpus: u8[>..] = [];
    var artifacts: u8[>..] = [];
    var goose_home: u8[>..] = [];
    let dirs = Directories {
        root: root,
        corpus: corpus,
        artifacts: artifacts,
        goose_home: goose_home,
    };
    if prepare_engine_dirs(options, job.target, resolved, dirs) != 0 {
        return 2;
    }
    var self_path: u8[>..] = [];
    if coverage_io::self_path(self_path) != 0 {
        write_stderr("ERROR: cannot locate goosetest executable for fuzz compiler wrapper.\n");
        return 2;
    }
    return stage_and_run_case(options, job, resolved, self_path[..], dirs);
}

fn stage_and_run_case(
    options: arguments::Options&, job: CaseTarget, resolved: fuzz_engine::Plan&,
    self_path: const u8[:], dirs: Directories
) -> i32 {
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
    let spec = command::runner_spec(options, job.configuration, job.target_index, job.target, output,
        buffers);
    if output.error.len == 0 {
        generate_entry(output, job.manifest, job.case_index, spec);
    }
    if generation::status(output) != 0 {
        write_stderr(str("ERROR: fuzz generation: ", output.error, "\n"));
        return 2;
    }
    var build_source: u8[>..] = [];
    if pipeline::build_input(options, job.target, buffers.main_build[..], build_source) != 0 {
        return 2;
    }
    if pipeline::stage_ephemeral(options, output, job.target, build_source[..]) != 0 {
        return 2;
    }
    if options.keep_generated {
        staging::keep_ephemeral();
    }
    let driver = str(dirs.root, "/fuzz_driver.c");
    let header = str(dirs.root, "/fuzz_target.h");
    let binary = str(dirs.root, "/fuzzer");
    let build_status = build_fuzzer(options, job.target, BuildPlan {
        resolved: resolved,
        wrapper: self_path,
        fuzz_root: dirs.root[..],
        driver: driver[..],
        header: header[..],
        binary: binary[..],
        goose_home: dirs.goose_home[..],
    });
    if build_status != 0 {
        return build_status;
    }
    return execute_fuzzer(options, resolved, job, binary[..], dirs);
}

fn run_target(
    options: arguments::Options&, configuration: config::Configuration&,
    inventory: discovery::Inventory&, target_index: i64, target: command::Target
) -> i32 {
    var records: discovery::MirrorRecord[>..] = [];
    var audit = discovery::new_mirror_audit(records);
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var error_path: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, error_path);
    discovery::set_target_name(manifest, target.name);
    discovery::inspect_project(audit, manifest, inventory, target_index);
    let selected = selection::Options {
        filter: options.filter,
        suite: selection::Suite.Fuzz,
    };
    var worst: i32 = 0;
    for entry, index in manifest.cases {
        if entry.disabled || !selection::matches(manifest, entry, selected) {
            continue;
        }
        let status = run_case(options, CaseTarget {
            configuration: configuration,
            manifest: manifest,
            target_index: target_index,
            target: target,
            case_index: index,
        });
        if status >= 128 || status == 2 {
            return status;
        }
        if status == 1 {
            worst = 1;
            if options.fail_fast {
                return 1;
            }
        }
    }
    return worst;
}

fn execute_targets(
    options: arguments::Options&, configuration: config::Configuration&,
    inventory: discovery::Inventory&, selected: i64[:], workspace: const u8[:]
) -> i32 {
    var worst: i32 = 0;
    for target_index in selected {
        let target = targets::selected_target(configuration, target_index, workspace);
        let status = run_target(options, configuration, inventory, target_index, target);
        if status >= 128 || status == 2 {
            return status;
        }
        if status == 1 {
            worst = 1;
            if options.fail_fast {
                return 1;
            }
        }
    }
    return worst;
}

fn run_locked(
    options: arguments::Options&, configuration: config::Configuration&,
    inventory: discovery::Inventory&, selected: i64[:]
) -> i32 {
    var workspace: u8[>..] = [];
    let fd = staging::workspace(options.project, options.cache_root, workspace);
    if fd < 0 {
        if staging::contended(fd) {
            write_stderr("ERROR: another goosetest run holds the execution lock; fuzz run incomplete.\n");
        } else {
            write_stderr(str("ERROR: workspace cache for project ", options.project,
                ": native error ", -fd, "\n"));
        }
        return 2;
    }
    var status = execute_targets(options, configuration, inventory, selected, workspace[..]);
    let closed = filesystem::close_project(fd);
    if closed != 0 {
        write_stderr(str("ERROR: execution lock release: ", closed, "\n"));
        status = 2;
    }
    return status;
}
