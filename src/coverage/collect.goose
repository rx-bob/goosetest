// Per-target provider collection: profiles, compiled source set, index, and mapped hits.
namespace coverage;

import std;

import src.coverage.collector;
import src.coverage.compiled_files;
import src.coverage.gcov;
import src.coverage.gcov_export;
import src.coverage.gcov_parse;
import src.coverage.llvm;
import src.coverage.llvm_parse;
import src.coverage.mapping;
import src.coverage.merge;
import src.coverage.model;
import src.coverage.provider;
import src.coverage.source_index;
import src.coverage.source_index_io;
import src.platform.process;

struct MapInput {
    parse: ParseBuffers&,
    index: SourceIndexBuffers&,
    mapping: MappingBuffers&,
    compiled: CompiledBuffers&,
}

fn has_suffix(value: const u8[:], suffix: const u8[:]) -> bool {
    return value.len >= suffix.len && value[value.len - suffix.len..] == suffix;
}

// A partial run keeps its profiles; the target records why the data is not complete.
fn run_end_error(end: RunEnd) -> const u8[:] {
    match end {
        Completed => {
            return "";
        },
        Deadline => {
            return "target exceeded its deadline before the run completed";
        },
        Cancelled => {
            return "target was cancelled before the run completed";
        },
        Failed => {
            return "target ended before the run completed";
        },
    }
}

fn target_status(end: RunEnd) -> TargetStatus {
    if end == RunEnd.Completed {
        return TargetStatus.Complete;
    }
    return TargetStatus.Incomplete;
}

fn generated_name(entry: const u8[:], out: u8[>..]&) -> bool {
    var start = 0;
    var index = 0;
    while index < entry.len {
        if entry[index] == '/' {
            start = index + 1;
        }
        index += 1;
    }
    let name = entry[start..];
    if !has_suffix(name, ".goose") || name.len == 6 {
        return false;
    }
    out.append(name[..name.len - 6]);
    out.append(".c");
    return true;
}

fn project_path(project: const u8[:], path: const u8[:], out: u8[>..]&) -> bool {
    if path.len == 0 || path.len > 4096 {
        return false;
    }
    if path[0] == '/' {
        out.append(path);
        return true;
    }
    out.append(project);
    if out.len > 0 && out[out.len - 1] != '/' {
        out.push('/');
    }
    out.append(path);
    return true;
}

fn find_generated_c(project: const u8[:], compiler_home: const u8[:], entry: const u8[:],
    output: u8[>..]&) -> bool {
    var root: u8[>..] = [];
    if !project_path(project, compiler_home, root) {
        return false;
    }
    root.append("/build/prog");
    var listing: u8[>..] = [];
    if !list_dir(root, listing) {
        return false;
    }
    var expected: u8[>..] = [];
    let named = generated_name(entry, expected);
    var start = 0;
    for index in 0..listing.len + 1 {
        if index < listing.len && listing[index] != '\n' {
            continue;
        }
        let name = listing[start..index];
        start = index + 1;
        if name.len == 0 {
            continue;
        }
        let directory = str(root, "/", name);
        if named {
            let candidate = str(directory, "/", expected[..]);
            if file_exists(candidate) {
                output.append(candidate);
                return true;
            }
        }
        var files: u8[>..] = [];
        if !list_dir(directory, files) {
            continue;
        }
        var file_start = 0;
        for file_index in 0..files.len + 1 {
            if file_index < files.len && files[file_index] != '\n' {
                continue;
            }
            let file = files[file_start..file_index];
            file_start = file_index + 1;
            if has_suffix(file, ".c") {
                output.append(str(directory, "/", file));
                return true;
            }
        }
    }
    return false;
}

fn fail_target(collector: Collector&, plan: TargetPlan, target: const u8[:], end: RunEnd,
    message: const u8[:]) -> bool {
    let key = target_key(target);
    let detail = if end == RunEnd.Completed {
        message
    } else {
        run_end_error(end)
    };
    let status = if end == RunEnd.Completed {
        TargetStatus.Failed
    } else {
        TargetStatus.Incomplete
    };
    add_plan_failure(collector, plan, key, status, detail);
    warn_failure(key, detail);
    return false;
}

fn provider_profiles(collector: Collector&, plan: TargetPlan, end: RunEnd,
    limits: process::Limits) -> bool {
    let tools = Tools {
        profdata: plan.profdata_tool[..],
        cov: plan.cov_tool[..]
    };
    let profiles = str(plan.tool_root, "/profiles");
    let profdata = str(plan.tool_root, "/merged.profdata");
    let export_path = str(plan.tool_root, "/export.json");
    let merged = merge_profiles(tools, profiles, profdata, limits);
    if merged != ProviderError.None {
        return fail_target(collector, plan, plan.target, end, provider_error_text(merged));
    }
    let exported = export_coverage(tools, plan.tool_binary[..], profdata, export_path, limits);
    if exported != ProviderError.None {
        return fail_target(collector, plan, plan.target, end, provider_error_text(exported));
    }
    return true;
}

fn map_target(collector: Collector&, plan: TargetPlan, end: RunEnd,
    input: MapInput&) -> bool {
    for warning in input.compiled.warnings {
        warn_mapping(warning);
    }
    for warning in input.index.warnings {
        warn_mapping(warning);
    }
    let parsed = parse_export(str(plan.tool_root, "/export.json"), input.parse);
    if parsed.error != ParseError.None {
        return fail_target(collector, plan, plan.target, end,
            provider_error_text(ProviderError.Parse));
    }
    for warning in parsed.warnings {
        warn_mapping(warning);
    }
    let mapped = map(parsed.symbols, input.index, input.mapping);
    return emit_target(collector, plan, end, mapped, input.compiled.files[..]);
}

fn emit_target(collector: Collector&, plan: TargetPlan, end: RunEnd,
    mapped: MappingResult, files: const u8[:][:]) -> bool {
    if mapped.error != MappingError.None {
        return fail_target(collector, plan, plan.target, end, "symbol mapping failed");
    }
    for warning in mapped.warnings {
        warn_mapping(warning);
    }
    var functions: FunctionHit[>..] = [];
    for position in 0..mapped.functions.len {
        let hit = mapped.functions[position];
        functions.push(FunctionHit {
                qualified_name: hit.qualified_name,
                file: mapped.files[position],
                line: hit.line,
                hits: hit.hits
            });
    }
    let selected = select(plan.backend, collector.config.profile);
    add_result(collector, ProviderResult {
            target: target_key(plan.target),
            profile: collector.config.profile,
            compiler: plan.compiler[..],
            backend: plan.backend,
            accuracy: selected.accuracy,
            status: target_status(end),
            error: run_end_error(end),
            files: files,
            functions: functions[..]
        });
    return true;
}

fn collectable(collector: Collector&, plan: TargetPlan, end: RunEnd) -> bool {
    if !plan.ready {
        return false;
    }
    if select(plan.backend).capabilities.profiles {
        return true;
    }
    return fail_target(collector, plan, plan.target, end,
        "coverage is unsupported for this compiler");
}

fn gcov_profiles(plan: TargetPlan, storage: u8[>..]&,
    profiles: const u8[:][>..]&) -> const u8[:] {
    let scanned = gcov_scan(str(plan.tool_root, "/profiles"), storage, profiles);
    if scanned != GcovScanError.None {
        return gcov_scan_text(scanned);
    }
    if profiles.len == 0 {
        return "no gcov profile data was written";
    }
    return "";
}

fn gcov_input(project: const u8[:], plan: TargetPlan, compiler_home: const u8[:],
    generated: const u8[:], input: GcovExportInput&) -> bool {
    var resolved: u8[>..] = [];
    if !project_path(project, compiler_home, resolved) {
        return false;
    }
    input.tool.append(plan.gcov_tool[..]);
    input.pairs_dir.append(str(plan.tool_root, "/gcov-pairs")[..]);
    input.cache_root.append(resolved[..]);
    input.object_root.append(plan.object_root[..]);
    input.source.append(generated);
    return true;
}

fn collect_gcov(collector: Collector&, plan: TargetPlan, compiler_home: const u8[:],
    end: RunEnd, limits: process::Limits) -> bool {
    var compiled_paths, source_names: u8[>..] = [], [];
    var compiled_spans: CompiledSpan[>..] = [];
    var source_functions: SourceFunction[>..] = [];
    var compiled_files, mapped_files: const u8[:][>..] = [], [];
    var compiled_warnings, source_warnings, mapping_warnings: Warning[>..] = [], [], [];
    var export_warnings: Warning[>..] = [];
    var export_storage: u8[>..] = [];
    var compiled_targets: u8[>..] = [];
    var symbol_spans: GcovSymbolSpan[>..] = [];
    var symbol_names: u8[>..] = [];
    var symbols: SymbolCount[>..] = [];
    var mapped_functions: FunctionCoverage[>..] = [];
    var profile_storage: u8[>..] = [];
    var profiles: const u8[:][>..] = [];
    var compiled = CompiledBuffers {
        paths: compiled_paths,
        spans: compiled_spans,
        files: compiled_files,
        warnings: compiled_warnings,
        targets: compiled_targets
    };
    var index = SourceIndexBuffers {
        functions: source_functions,
        names: source_names,
        warnings: source_warnings
    };
    var parse = GcovParseBuffers {
        spans: symbol_spans,
        names: symbol_names,
        symbols: symbols
    };
    var mapping = MappingBuffers {
        provider_symbols_only: collector.config.profile == "optimized",
        functions: mapped_functions,
        files: mapped_files,
        warnings: mapping_warnings
    };
    let profiles_problem = gcov_profiles(plan, profile_storage, profiles);
    if profiles_problem.len > 0 {
        return fail_target(collector, plan, plan.target, end, profiles_problem);
    }
    var input = GcovExportInput {
        ..
    };
    var generated: u8[>..] = [];
    if !find_generated_c(collector.config.project, compiler_home, plan.entry, generated) {
        return fail_target(collector, plan, plan.target, end, "generated C file is missing");
    }
    let problem = source_scan(collector.config.project, plan, generated[..],
        compiled, index);
    if problem.len > 0 {
        return fail_target(collector, plan, plan.target, end, problem);
    }
    if !gcov_input(collector.config.project, plan, compiler_home, generated[..], input) {
        return fail_target(collector, plan, plan.target, end,
            "gcov object files are missing for the collected profiles");
    }
    let exported = gcov_export(input, profiles[..], limits, parse, export_warnings, export_storage);
    if !report_export(collector, plan, end, exported, export_warnings[..]) {
        return false;
    }
    let mapped = map(parse.symbols[..], index, mapping);
    return emit_target(collector, plan, end, mapped, compiled.files[..]);
}

fn report_export(collector: Collector&, plan: TargetPlan, end: RunEnd,
    exported: GcovExportResult, warnings: Warning[:]) -> bool {
    for warning in warnings {
        warn_mapping(warning);
    }
    if exported.error == GcovExportError.None {
        return true;
    }
    var text = gcov_export_text(exported.error);
    if exported.message.len > 0 {
        return fail_target(collector, plan, plan.target, end, exported.message[..]);
    }
    return fail_target(collector, plan, plan.target, end, text);
}

fn source_problem(project: const u8[:], plan: TargetPlan&,
    compiler_home: const u8[:], compiled: CompiledBuffers&,
    index: SourceIndexBuffers&) -> const u8[:] {
    var generated: u8[>..] = [];
    if !find_generated_c(project, compiler_home, plan.entry, generated) {
        return "generated C file is missing";
    }
    return source_scan(project, plan, generated[..], compiled, index);
}

fn source_scan(project: const u8[:], plan: TargetPlan&,
    generated: const u8[:], compiled: CompiledBuffers&,
    index: SourceIndexBuffers&) -> const u8[:] {
    var generated_text: u8[>..] = [];
    if !read_file(generated, generated_text) {
        return "generated C file is unreadable";
    }
    let scan_input = CompiledInput {
        project: project,
        entry: plan.entry,
        test_roots: plan.test_roots,
        target: plan.target,
        configured: plan.test_roots.len > 0
    };
    var indexed: const u8[:][>..] = [];
    if !scan_local_imports(plan.runner_imports, scan_input, compiled, index, indexed) {
        return "project import scan failed";
    }
    if scan_compiled(generated_text[..], scan_input, compiled) != CompiledScanError.None {
        return "compiled file scan failed";
    }
    if build_index(project, compiled.files[..], index, indexed[..]) != SourceIndexError.None {
        return "source index failed";
    }
    return "";
}

fn collect_llvm(collector: Collector&, plan: TargetPlan, compiler_home: const u8[:],
    end: RunEnd) -> bool {
    var compiled_paths, source_names, names: u8[>..] = [], [], [];
    var compiled_spans: CompiledSpan[>..] = [];
    var source_functions: SourceFunction[>..] = [];
    var compiled_files, mapped_files: const u8[:][>..] = [], [];
    var compiled_warnings, source_warnings: Warning[>..] = [], [];
    var parse_warnings, mapping_warnings: Warning[>..] = [], [];
    var compiled_targets: u8[>..] = [];
    var spans: SymbolSpan[>..] = [];
    var symbols: SymbolCount[>..] = [];
    var mapped_functions: FunctionCoverage[>..] = [];
    var compiled = CompiledBuffers {
        paths: compiled_paths,
        spans: compiled_spans,
        files: compiled_files,
        warnings: compiled_warnings,
        targets: compiled_targets
    };
    var index = SourceIndexBuffers {
        functions: source_functions,
        names: source_names,
        warnings: source_warnings
    };
    var parse = ParseBuffers {
        spans: spans,
        names: names,
        symbols: symbols,
        warnings: parse_warnings
    };
    var mapping = MappingBuffers {
        functions: mapped_functions,
        files: mapped_files,
        warnings: mapping_warnings
    };
    let problem = source_problem(collector.config.project, plan,
        compiler_home, compiled, index);
    if problem.len > 0 {
        return fail_target(collector, plan, plan.target, end, problem);
    }
    var input = MapInput {
        parse: parse,
        index: index,
        mapping: mapping,
        compiled: compiled
    };
    return map_target(collector, plan, end, input);
}

fn collect(collector: Collector&, plan: TargetPlan, compiler_home: const u8[:], end: RunEnd,
    limits: process::Limits) -> bool {
    if !collectable(collector, plan, end) {
        return false;
    }
    if plan.backend == Backend.Gcov {
        return collect_gcov(collector, plan, compiler_home, end, limits);
    }
    if !provider_profiles(collector, plan, end, limits) {
        return false;
    }
    return collect_llvm(collector, plan, compiler_home, end);
}
