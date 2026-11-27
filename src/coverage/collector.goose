// Default-on coverage collection: per-target artifacts, one merge, one report write.
namespace coverage;

import os;
import std;

import src.arguments;
import src.coverage.llvm;
import src.coverage.merge;
import src.coverage.model;
import src.platform.coverage_io;
import src.platform.process;

struct Span {
    offset: i64 = 0,
    length: i64 = 0,
}
struct HitRecord {
    name: Span = Span {
        ..
    },
    file: Span = Span {
        ..
    },
    line: i64 = 0,
    hits: i64 = 0,
}
struct TargetRecord {
    target: Span = Span {
        ..
    },
    profile: Span = Span {
        ..
    },
    compiler: Span = Span {
        ..
    },
    error: Span = Span {
        ..
    },
    backend: Backend = Backend.Unknown,
    accuracy: Accuracy = Accuracy.Exact,
    status: TargetStatus = TargetStatus.NotRun,
    hit_start: i64 = 0,
    hit_count: i64 = 0,
    file_start: i64 = 0,
    file_count: i64 = 0,
}
struct CollectorConfig {
    enabled: bool = false,
    project: const u8[:] = ".",
    output: const u8[:] = "coverage/goose.json",
    profile: const u8[:] = "debug",
    suite: const u8[:] = "all",
    filter: const u8[:] = "",
    filtered: bool = false,
    fail_fast: bool = false,
    strict: bool = false,
}
struct Collector {
    config: CollectorConfig = CollectorConfig {
        ..
    },
    arena: u8[>..]&,
    hits: HitRecord[>..]&,
    files: Span[>..]&,
    targets: TargetRecord[>..]&,
    failure: bool = false,
}
struct TargetPlan {
    ready: bool = false,
    target: const u8[:] = "",
    entry: const u8[:] = "",
    compiler: u8[..4096] = [],
    wrapper: u8[..4096] = [],
    child_root: u8[..4096] = [],
    tool_root: u8[..4096] = [],
    tool_binary: u8[..4096] = [],
    profdata_tool: u8[..4096] = [],
    cov_tool: u8[..4096] = [],
    error: const u8[:] = "",
}
struct Completion {
    status: i32 = 0,
    covered: i64 = 0,
    functions: i64 = 0,
    path: const u8[:] = "",
    written: bool = false,
}

fn new_collector(config: CollectorConfig, arena: u8[>..]&, hits: HitRecord[>..]&,
    files: Span[>..]&, targets: TargetRecord[>..]&) -> Collector {
    assert(arena.len == 0);
    assert(hits.len == 0);
    assert(files.len == 0);
    assert(targets.len == 0);
    return Collector {
        config: config,
        arena: arena,
        hits: hits,
        files: files,
        targets: targets,
    };
}

fn target_key(name: const u8[:]) -> const u8[:] {
    if name.len == 0 {
        return "default";
    }
    return name;
}

fn append_span(collector: Collector&, value: const u8[:]) -> Span {
    let span = Span {
        offset: collector.arena.len,
        length: value.len
    };
    collector.arena.append(value);
    return span;
}

fn span_text(collector: Collector&, span: Span) -> const u8[:] {
    return collector.arena[span.offset..span.offset + span.length];
}

fn add_result(collector: Collector&, result: ProviderResult) {
    let target = append_span(collector, result.target);
    let profile = append_span(collector, result.profile);
    let compiler = append_span(collector, result.compiler);
    let error = append_span(collector, result.error);
    let hit_start = collector.hits.len;
    for hit in result.functions {
        collector.hits.push(HitRecord {
                name: append_span(collector, hit.qualified_name),
                file: append_span(collector, hit.file),
                line: hit.line,
                hits: hit.hits
            });
    }
    let file_start = collector.files.len;
    for file in result.files {
        collector.files.push(append_span(collector, file));
    }
    collector.targets.push(TargetRecord {
            target: target,
            profile: profile,
            compiler: compiler,
            error: error,
            backend: result.backend,
            accuracy: result.accuracy,
            status: result.status,
            hit_start: hit_start,
            hit_count: collector.hits.len - hit_start,
            file_start: file_start,
            file_count: collector.files.len - file_start
        });
}

fn add_failure(collector: Collector&, target: const u8[:], status: TargetStatus,
    message: const u8[:], compiler: const u8[:], backend: Backend) {
    let files: const u8[:][0] = [];
    let functions: FunctionHit[0] = [];
    add_result(collector, ProviderResult {
            target: target,
            profile: collector.config.profile,
            compiler: compiler,
            backend: backend,
            status: status,
            error: message,
            files: files,
            functions: functions
        });
    collector.failure = true;
}

// A target whose toolchain was never detected makes no honest compiler or backend claim.
fn add_plan_failure(collector: Collector&, plan: TargetPlan, target: const u8[:],
    status: TargetStatus, message: const u8[:]) {
    if !plan.ready {
        add_failure(collector, target, status, message, "", Backend.Unknown);
        return;
    }
    add_failure(collector, target, status, message, plan.compiler[..], Backend.Llvm);
}

fn warn_failure(target: const u8[:], message: const u8[:]) {
    write_stderr(str("WARNING: coverage ", target, ": ", message, "\n"));
}

fn warning_line(warning: Warning) -> u8[>..] {
    if warning.target.len == 0 {
        return str("WARNING: coverage ", warning.code, ": ", warning.message, "\n");
    }
    return str("WARNING: coverage ", warning.code, " ", warning.target, ": ",
        warning.message, "\n");
}

fn warn_mapping(warning: Warning) {
    write_stderr(warning_line(warning));
}

fn append_project_prefix(out: u8[>..]&, project: const u8[:]) {
    if project.len == 0 || project == "." {
        return;
    }
    out.append(project);
    if out[out.len - 1] != '/' {
        out.push('/');
    }
}

fn fill_paths(collector: Collector&, plan: TargetPlan&, binary_path: const u8[:]) {
    plan.child_root.append("goosetest_generated/coverage/");
    plan.child_root.append(target_key(plan.target));
    plan.child_root.push('/');
    plan.child_root.append(collector.config.profile);
    var prefix: u8[>..] = [];
    append_project_prefix(prefix, collector.config.project);
    plan.tool_root.append(prefix[..]);
    plan.tool_root.append(plan.child_root[..]);
    plan.tool_binary.append(prefix[..]);
    plan.tool_binary.append("goosetest_generated/");
    plan.tool_binary.append(binary_path);
}

fn make_coverage_dirs(collector: Collector&, plan: TargetPlan&) -> bool {
    var base: u8[>..] = [];
    append_project_prefix(base, collector.config.project);
    base.append("goosetest_generated");
    if !make_dir(base) {
        return false;
    }
    let coverage_dir = str(base, "/coverage");
    if !make_dir(coverage_dir) {
        return false;
    }
    let target_dir = str(coverage_dir, "/", target_key(plan.target));
    if !make_dir(target_dir) {
        return false;
    }
    if !make_dir(str(target_dir, "/", collector.config.profile)) {
        return false;
    }
    return make_dir(str(plan.tool_root, "/profiles"));
}

fn delete_old(plan: TargetPlan&, name: const u8[:]) -> bool {
    let path = str(plan.tool_root, "/", name);
    return !file_exists(path) || delete_file(path);
}

fn clean_target(plan: TargetPlan&) -> bool {
    if !clean_profiles(str(plan.tool_root, "/profiles")) {
        return false;
    }
    return delete_old(plan, "export.json") && delete_old(plan, "merged.profdata")
        && delete_old(plan, "exit.c") && delete_old(plan, "compile.log")
        && delete_old(plan, "toolchain.txt");
}

fn detect_provider(plan: TargetPlan&, options: arguments::Options&, limits: process::Limits) -> bool {
    var child_capture: u8[>..] = [];
    child_capture = str(plan.child_root, "/toolchain.txt");
    var tool_capture: u8[>..] = [];
    tool_capture = str(plan.tool_root, "/toolchain.txt");
    var compiler: u8[>..] = [];
    if !detect_compiler(options.compiler, options.project, child_capture, tool_capture, limits,
        compiler) {
        plan.error = "cannot determine the C compiler";
        return false;
    }
    plan.compiler.append(compiler[..]);
    var wrapper: u8[>..] = [];
    if coverage_io::self_path(wrapper) != 0 {
        plan.error = "cannot determine the goosetest executable";
        return false;
    }
    plan.wrapper.append(wrapper[..]);
    var tool_storage: u8[>..] = [];
    var tools = Tools {
        ..
    };
    var missing: u8[>..] = [];
    if !detect_tools(plan.tool_root, limits, tool_storage, tools, missing) {
        plan.error = "llvm-profdata or llvm-cov is unavailable";
        return false;
    }
    plan.profdata_tool.append(tools.profdata);
    plan.cov_tool.append(tools.cov);
    return true;
}

fn prepare(collector: Collector&, options: arguments::Options&, target_name: const u8[:],
    target_entry: const u8[:], binary_path: const u8[:]) -> TargetPlan {
    var plan = TargetPlan {
        target: target_name,
        entry: target_entry,
    };
    if !collector.config.enabled {
        return plan;
    }
    fill_paths(collector, plan, binary_path);
    if !make_coverage_dirs(collector, plan) {
        plan.error = "cannot create the coverage artifact directory";
        return plan;
    }
    if !clean_target(plan) {
        plan.error = "cannot clean stale coverage artifacts";
        return plan;
    }
    let limits = process::Limits {
        deadline_ms: options.compile_timeout_seconds * 1000,
        grace_ms: 1000
    };
    if !detect_provider(plan, options, limits) {
        return plan;
    }
    plan.ready = true;
    return plan;
}

fn build_environment(plan: TargetPlan, entries: const u8[:][>..]&, storage: u8[>..]&) -> bool {
    if !plan.ready {
        return false;
    }
    var shim: u8[>..] = [];
    shim = str(plan.child_root, "/exit.c");
    var log: u8[>..] = [];
    log = str(plan.child_root, "/compile.log");
    return append_build_environment(entries, storage, BuildConfig {
            real_compiler: plan.compiler[..],
            shim: shim[..],
            log: log[..]
        });
}

fn test_environment(plan: TargetPlan, entries: const u8[:][>..]&, storage: u8[>..]&) -> bool {
    if !plan.ready {
        return false;
    }
    var profiles: u8[>..] = [];
    profiles = str(plan.child_root, "/profiles");
    return append_test_environment(entries, storage, profiles[..]);
}
