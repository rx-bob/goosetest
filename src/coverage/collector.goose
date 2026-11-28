// Default-on coverage collection: per-target artifacts, one merge, one report write.
namespace coverage;

import os;
import std;

import src.arguments;
import src.coverage.gcov;
import src.coverage.gcov_export;
import src.coverage.llvm;
import src.coverage.merge;
import src.coverage.model;
import src.coverage.provider;
import src.discovery.paths;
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
    configured: bool = false,
    // Fixed generated_at in Unix seconds for reproducible renders; -1 derives it.
    epoch: i64 = -1,
    project: const u8[:] = ".",
    output: const u8[:] = "coverage/goose.json",
    profile: const u8[:] = "debug",
    suite: const u8[:] = "all",
    filter: const u8[:] = "",
    filtered: bool = false,
    fail_fast: bool = false,
    strict: bool = false,
}
struct Completion {
    status: i32 = 0,
    covered: i64 = 0,
    functions: i64 = 0,
    path: const u8[:] = "",
    written: bool = false,
}
struct Collector {
    config: CollectorConfig = CollectorConfig {
        ..
    },
    arena: u8[>..]&,
    hits: HitRecord[>..]&,
    files: Span[>..]&,
    targets: TargetRecord[>..]&,
    detection: Detection = Detection {
        ..
    },
    gcov: GcovDetection = GcovDetection {
        ..
    },
    failure: bool = false,
    selection_warned: bool = false,
    // Set only after the report was written: a repeated finish returns this first result
    // instead of re-rendering or re-writing the document.
    published: bool = false,
    completion: Completion = Completion {
        ..
    },
}
struct TargetPlan {
    ready: bool = false,
    selection: bool = false,
    target: const u8[:] = "",
    entry: const u8[:] = "",
    compiler: u8[..4096] = [],
    wrapper: u8[..4096] = [],
    child_root: u8[..4096] = [],
    tool_root: u8[..4096] = [],
    tool_binary: u8[..4096] = [],
    object_root: u8[..4096] = [],
    profdata_tool: u8[..4096] = [],
    cov_tool: u8[..4096] = [],
    gcov_tool: u8[..4096] = [],
    backend: Backend = Backend.Unknown,
    error: const u8[:] = "",
    cancel_signal: i32 = 0,
}
// How the target process ended, independent of its exit status classification.
enum RunEnd {
    Completed,
    Failed,
    Deadline,
    Cancelled,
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

// One coverage directory segment: the configured target name, or default for a legacy project.
fn target_key(name: const u8[:]) -> const u8[:] {
    if name.len == 0 {
        return "default";
    }
    return name;
}

// A coverage target key is exactly one directory segment under goosetest_generated/coverage.
// Validation runs before any directory is created, so a rejected key never writes a path
// outside the generated coverage root. Config decoding already rejects these shapes; this
// check keeps the coverage layer safe when it is driven by another caller. The length bound
// is the shared configured-target bound, so a config-legal name always fits one segment.
fn valid_target_key(name: const u8[:], configured: bool) -> bool {
    if name.len == 0 {
        return !configured;
    }
    if name.len > discovery::MAX_TARGET_NAME_BYTES || name == "." || name == ".." {
        return false;
    }
    for c in name {
        if c == 0 || c == '/' || c == '\\' {
            return false;
        }
    }
    return true;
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

// Every attempted target is recorded exactly once: a provider result, a prepared-plan
// failure, or a pre-coverage failure the caller reports. Selection-excluded and not-run
// targets never appear.
fn has_target(collector: Collector&, target: const u8[:]) -> bool {
    for record in collector.targets {
        if span_text(collector, record.target) == target {
            return true;
        }
    }
    return false;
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
            accuracy: select(backend, collector.config.profile).accuracy,
            status: status,
            error: message,
            files: files,
            functions: functions
        });
    collector.failure = true;
}

fn add_plan_failure(collector: Collector&, plan: TargetPlan, target: const u8[:],
    status: TargetStatus, message: const u8[:]) {
    add_failure(collector, target, status, message, plan.compiler[..], plan.backend);
}

fn warn_failure(target: const u8[:], message: const u8[:]) {
    write_stderr(str("WARNING: coverage ", target, ": ", message, "\n"));
}

fn fail_plan(collector: Collector&, plan: TargetPlan, target: const u8[:],
    status: TargetStatus, message: const u8[:]) {
    add_plan_failure(collector, plan, target, status, message);
    if plan.selection {
        if collector.selection_warned {
            return;
        }
        collector.selection_warned = true;
    }
    warn_failure(target, message);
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

// Per-target artifacts live under <target-key>/<profile>/: the profile segment is an
// intentional addition to the documented <target-key> root. It mirrors the compiler cache
// layout and keeps a debug/optimized switch from reusing another profile's stale artifacts;
// cleanup only ever touches the current target's current profile directory.
fn fill_paths(collector: Collector&, plan: TargetPlan&, binary_path: const u8[:]) {
    plan.child_root.append("goosetest_generated/coverage/");
    plan.child_root.append(target_key(plan.target));
    plan.child_root.push('/');
    plan.child_root.append(collector.config.profile);
    var prefix: u8[>..] = [];
    append_project_prefix(prefix, collector.config.project);
    plan.tool_root.append(prefix[..]);
    plan.tool_root.append(plan.child_root[..]);
    plan.object_root.append(prefix[..]);
    plan.object_root.append("goosetest_generated");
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
    if !gcov_clean(str(plan.tool_root, "/profiles")) {
        return false;
    }
    if !gcov_pairs_clean(str(plan.tool_root, "/gcov-pairs"), 4096) {
        return false;
    }
    // compile.log is the pre-rename artifact name; remove it so an upgraded tree keeps no
    // stale compiled-source log beside compiled-c.txt.
    return delete_old(plan, "export.json") && delete_old(plan, "merged.profdata")
        && delete_old(plan, "exit.c") && delete_old(plan, "compiled-c.txt")
        && delete_old(plan, "compile.log") && delete_old(plan, "toolchain.txt")
        && delete_old(plan, "compiler-version.txt") && delete_old(plan, "gcov-version.txt");
}

fn ensure_detection(collector: Collector&, compiler: const u8[:], project: const u8[:],
    scratch: const u8[:], limits: process::Limits) -> bool {
    if collector.detection.status == ProbeStatus.Unprobed {
        collector.detection = detect(compiler, project, scratch, limits);
    }
    return collector.detection.status == ProbeStatus.Ready;
}

fn select_provider(collector: Collector&, plan: TargetPlan&, options: arguments::Options&,
    limits: process::Limits) -> bool {
    if !ensure_detection(collector, options.compiler[..], options.project, plan.tool_root[..],
        limits) {
        plan.backend = collector.detection.backend;
        plan.compiler.append(collector.detection.compiler[..]);
        plan.error = failure_text(collector.detection.status);
        plan.cancel_signal = collector.detection.cancel_signal;
        plan.selection = true;
        return false;
    }
    let selected = select(collector.detection.backend);
    plan.backend = selected.backend;
    plan.compiler.append(collector.detection.compiler[..]);
    if !selected.capabilities.instruments {
        plan.error = failure_text(ProbeStatus.Unsupported);
        plan.selection = true;
        return false;
    }
    var wrapper: u8[>..] = [];
    if coverage_io::self_path(wrapper) != 0 {
        plan.error = "cannot determine the goosetest executable";
        return false;
    }
    plan.wrapper.append(wrapper[..]);
    if selected.backend == Backend.Gcov {
        if !gcov_resolve(plan.compiler[..], options.project, plan.tool_root[..], limits,
            collector.gcov) {
            plan.error = gcov_failure_text(collector.gcov.status);
            plan.cancel_signal = collector.gcov.cancel_signal;
            plan.selection = true;
            return false;
        }
        plan.gcov_tool.append(collector.gcov.tool[..]);
        if !make_dir(str(plan.tool_root, "/profiles")) {
            plan.error = "cannot create the coverage profile directory";
            return false;
        }
        return true;
    }
    if selected.backend != Backend.Llvm {
        return true;
    }
    var tool_storage: u8[>..] = [];
    var tools = Tools {
        ..
    };
    var missing: u8[>..] = [];
    if !detect_tools(plan.tool_root, limits, tool_storage, tools, missing) {
        plan.error = "llvm-profdata or llvm-cov is unavailable";
        plan.selection = true;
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
    if !valid_target_key(target_name, collector.config.configured) {
        plan.error = "target key is not a single directory name";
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
    if !select_provider(collector, plan, options, limits) {
        return plan;
    }
    plan.ready = true;
    return plan;
}

fn build_environment(plan: TargetPlan, entries: const u8[:][>..]&, storage: u8[>..]&) -> bool {
    if !plan.ready {
        return false;
    }
    let selected = select(plan.backend);
    if !selected.capabilities.instruments {
        return false;
    }
    var shim: u8[>..] = [];
    shim = str(plan.child_root, "/exit.c");
    var log: u8[>..] = [];
    log = str(plan.child_root, "/compiled-c.txt");
    return append_build_environment(entries, storage, BuildConfig {
            real_compiler: plan.compiler[..],
            provider: selected.env_name,
            shim: shim[..],
            log: log[..]
        });
}

fn test_environment(plan: TargetPlan, entries: const u8[:][>..]&, storage: u8[>..]&) -> bool {
    if !plan.ready {
        return false;
    }
    let selected = select(plan.backend);
    if selected.backend == Backend.Gcov {
        return gcov_test_environment(plan.child_root[..], plan.object_root[..], entries, storage);
    }
    if !selected.capabilities.profiles {
        return false;
    }
    var profiles: u8[>..] = [];
    profiles = str(plan.child_root, "/profiles");
    return append_test_environment(entries, storage, profiles[..]);
}
