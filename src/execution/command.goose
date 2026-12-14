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

// Discovery products shared by generation and mirror auditing; both borrow from the caller.
struct MirrorInputs {
    manifest: discovery::Manifest&,
    audit: discovery::MirrorAudit&,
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
    runner_spec(options, configuration, target_index, target, output, buffers);
    if output.error.len > 0 {
        write_stderr(str("ERROR: ", output.error, "\nRun incomplete; no tests executed.\n"));
        return false;
    }
    return true;
}

fn runner_spec(options: arguments::Options&, configuration: config::Configuration&,
    target_index: i64, target: Target, output: generation::Output&,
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
    var setup = generation::EntryHook {};
    var teardown = generation::EntryHook {};
    var seed_roots: generation::SeedRoot[..64] = [];
    if target_index >= 0 {
        let configured = configuration.targets[target_index];
        setup = entry_hook(root_inputs::hook(config::target_setup(configuration, configured)));
        teardown = entry_hook(root_inputs::hook(config::target_teardown(configuration, configured)));
        collect_seed_roots(configuration, target_index, seed_roots);
    }
    return generation::RootSpec {
        packages: buffers.packages,
        goosetest_source: buffers.runtime[..],
        setup: setup,
        teardown: teardown,
        seed_roots: seed_roots,
        completion_path: "",
        fail_fast: options.fail_fast,
    };
}

fn collect_seed_roots(
    configuration: config::Configuration&, target_index: i64, out: generation::SeedRoot[..64]&
) {
    for root in configuration.roots {
        if root.target == target_index && root.kind == config::TestKind.Fuzz
            && root.seeds.offset >= 0 && out.len < 64 {
                out.push(generation::SeedRoot {
                    root: config::text_value(configuration, root.path),
                    seeds: config::text_value(configuration, root.seeds),
                });
        }
    }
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
