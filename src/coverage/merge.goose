// Deterministic current-run merge; caller owns buffers; providers supply hits and compiled paths.
namespace coverage;

import std;

import src.coverage.model;

struct FunctionHit {
    qualified_name: const u8[:] = "",
    file: const u8[:] = "",
    line: i64 = 0,
    hits: i64 = 0,
}
struct ProviderResult {
    target: const u8[:] = "",
    profile: const u8[:] = "",
    compiler: const u8[:] = "",
    backend: Backend = Backend.Unknown,
    accuracy: Accuracy = Accuracy.Exact,
    status: TargetStatus = TargetStatus.NotRun,
    error: const u8[:] = "",
    files: const u8[:][:],
    functions: const FunctionHit[:],
}
struct FileGroup {
    path: const u8[:] = "",
    start: i64 = 0,
    count: i64 = 0,
}
struct TargetBounds {
    hit_start: i64 = 0,
    hit_count: i64 = 0,
    kept_start: i64 = 0,
    kept_count: i64 = 0,
    start: i64 = 0,
    count: i64 = 0,
    group_start: i64 = 0,
    group_count: i64 = 0,
    file_start: i64 = 0,
    file_count: i64 = 0,
}
struct Buffers {
    limits: Limits = Limits {
        ..
    },
    files: FileCoverage[>..]&,
    functions: FunctionCoverage[>..]&,
    target_files: FileCoverage[>..]&,
    target_functions: FunctionCoverage[>..]&,
    targets: TargetCoverage[>..]&,
    warnings: Warning[>..]&,
    hits: FunctionHit[>..]&,
    kept: FunctionHit[>..]&,
    union_hits: FunctionHit[>..]&,
    groups: FileGroup[>..]&,
    bounds: TargetBounds[>..]&,
    paths: const u8[:][>..]&,
    error: Error = Error.None,
}

fn assert_empty(buffers: Buffers&) {
    assert(buffers.files.len == 0);
    assert(buffers.functions.len == 0);
    assert(buffers.target_files.len == 0);
    assert(buffers.target_functions.len == 0);
    assert(buffers.targets.len == 0);
    assert(buffers.warnings.len == 0);
    assert(buffers.hits.len == 0);
    assert(buffers.kept.len == 0);
    assert(buffers.union_hits.len == 0);
    assert(buffers.groups.len == 0);
    assert(buffers.bounds.len == 0);
    assert(buffers.paths.len == 0);
}

fn hit_name_less(left: FunctionHit, right: FunctionHit) -> bool {
    let names = compare_bytes(left.qualified_name, right.qualified_name);
    if names != 0 {
        return names < 0;
    }
    let files = compare_bytes(left.file, right.file);
    if files != 0 {
        return files < 0;
    }
    return left.line < right.line;
}

fn hit_file_less(left: FunctionHit, right: FunctionHit) -> bool {
    let files = compare_bytes(left.file, right.file);
    if files != 0 {
        return files < 0;
    }
    let names = compare_bytes(left.qualified_name, right.qualified_name);
    if names != 0 {
        return names < 0;
    }
    return left.line < right.line;
}

fn result_less(left: ProviderResult, right: ProviderResult) -> bool {
    return compare_bytes(left.target, right.target) < 0;
}

fn validate_providers(results: ProviderResult[:], limits: Limits) -> Error {
    let limit_error = validate_limits(limits);
    if limit_error != Error.None {
        return limit_error;
    }
    var function_count: i64 = 0;
    var file_count: i64 = 0;
    for result in results {
        if result.target.len > limits.max_name_bytes || result.profile.len > limits.max_name_bytes
            || result.compiler.len > limits.max_name_bytes || result.error.len > limits.max_name_bytes {
            return Error.NameLimit;
        }
        function_count += result.functions.len;
        if function_count > limits.max_functions {
            return Error.FunctionLimit;
        }
        file_count += result.files.len;
        if file_count > limits.max_files {
            return Error.FileLimit;
        }
        for entry in result.functions {
            if entry.qualified_name.len > limits.max_name_bytes || entry.file.len > limits.max_name_bytes {
                return Error.NameLimit;
            }
            if entry.line < 0 || entry.hits < 0 {
                return Error.NegativeCount;
            }
        }
        for path in result.files {
            if path.len > limits.max_name_bytes {
                return Error.NameLimit;
            }
        }
    }
    return Error.None;
}

fn push_coverage(out: FunctionCoverage[>..]&, entry: FunctionHit) {
    out.push(FunctionCoverage {
            qualified_name: entry.qualified_name,
            line: entry.line,
            hits: entry.hits,
            covered: entry.hits > 0
        });
}

fn push_warning(buffers: Buffers&, code: const u8[:], target: const u8[:], message: const u8[:]) {
    if buffers.warnings.len >= buffers.limits.max_warnings {
        buffers.error = Error.WarningLimit;
        return;
    }
    buffers.warnings.push(Warning {
            code: code,
            target: target,
            message: message
        });
}

fn dedupe_target(result: ProviderResult, start: i64, count: i64, keep_start: i64,
    buffers: Buffers&) -> i64 {
    var index = start;
    let end = start + count;
    while index < end {
        let name = buffers.hits[index].qualified_name;
        let first_file = buffers.hits[index].file;
        var line = buffers.hits[index].line;
        var total: i64 = 0;
        var ambiguous = false;
        var next = index;
        while next < end && buffers.hits[next].qualified_name == name {
            if buffers.hits[next].file != first_file {
                ambiguous = true;
            }
            total += buffers.hits[next].hits;
            if buffers.hits[next].line < line {
                line = buffers.hits[next].line;
            }
            next += 1;
        }
        if ambiguous {
            push_warning(buffers, "ambiguous_function", result.target, name);
        } else {
            buffers.kept.push(FunctionHit {
                    qualified_name: name,
                    file: first_file,
                    line: line,
                    hits: total
                });
        }
        index = next;
    }
    return buffers.kept.len - keep_start;
}

fn append_target_groups(keep_start: i64, keep_count: i64, buffers: Buffers&) {
    var index = keep_start;
    let end = keep_start + keep_count;
    while index < end {
        let path = buffers.kept[index].file;
        let start = buffers.target_functions.len;
        while index < end && buffers.kept[index].file == path {
            push_coverage(buffers.target_functions, buffers.kept[index]);
            buffers.union_hits.push(buffers.kept[index]);
            index += 1;
        }
        buffers.groups.push(FileGroup {
                path: path,
                start: start,
                count: buffers.target_functions.len - start
            });
    }
}

fn merge_target(result: ProviderResult, buffers: Buffers&) {
    var bounds = TargetBounds {
        hit_start: buffers.hits.len,
        kept_start: buffers.kept.len,
        start: buffers.target_functions.len,
        group_start: buffers.groups.len,
        ..
    };
    for entry in result.functions {
        buffers.hits.push(entry);
    }
    bounds.hit_count = buffers.hits.len - bounds.hit_start;
    sort(buffers.hits[bounds.hit_start..bounds.hit_start + bounds.hit_count]) {
        left,
        right => hit_name_less(left, right)
    };
    bounds.kept_count = dedupe_target(result, bounds.hit_start, bounds.hit_count, bounds.kept_start,
        buffers);
    sort(buffers.kept[bounds.kept_start..bounds.kept_start + bounds.kept_count]) {
        left,
        right => hit_file_less(left, right)
    };
    append_target_groups(bounds.kept_start, bounds.kept_count, buffers);
    bounds.count = buffers.target_functions.len - bounds.start;
    bounds.group_count = buffers.groups.len - bounds.group_start;
    buffers.bounds.push(bounds);
}

fn collect_target_paths(result: ProviderResult, position: i64, buffers: Buffers&) -> i64 {
    let start = buffers.paths.len;
    for path in result.files {
        buffers.paths.push(path);
    }
    let first = buffers.bounds[position].group_start;
    let end = first + buffers.bounds[position].group_count;
    for index in first..end {
        buffers.paths.push(buffers.groups[index].path);
    }
    return start;
}

fn build_target_files(result: ProviderResult, position: i64, buffers: Buffers&) {
    let start = buffers.target_files.len;
    let path_start = collect_target_paths(result, position, buffers);
    let path_end = buffers.paths.len;
    sort(buffers.paths[path_start..path_end]) {
        left,
        right => compare_bytes(left, right) < 0
    };
    var group_index = buffers.bounds[position].group_start;
    let group_end = group_index + buffers.bounds[position].group_count;
    var path_index = path_start;
    while path_index < path_end {
        let path = buffers.paths[path_index];
        path_index += 1;
        while path_index < path_end && buffers.paths[path_index] == path {
            path_index += 1;
        }
        if group_index < group_end && buffers.groups[group_index].path == path {
            let group = buffers.groups[group_index];
            let functions = buffers.target_functions[group.start..group.start + group.count];
            buffers.target_files.push(FileCoverage {
                    path: path,
                    summary: summarize(functions),
                    functions: functions
                });
            group_index += 1;
        } else {
            buffers.target_files.push(FileCoverage {
                    path: path,
                    functions: buffers.target_functions[0..0]
                });
        }
    }
    buffers.bounds[position].file_start = start;
    buffers.bounds[position].file_count = buffers.target_files.len - start;
}

fn finish_targets(results: ProviderResult[:], order: i64[:], buffers: Buffers&) {
    for position in 0..order.len {
        build_target_files(results[order[position]], position, buffers);
    }
    for position in 0..order.len {
        let result = results[order[position]];
        let bounds = buffers.bounds[position];
        buffers.targets.push(TargetCoverage {
                name: result.target,
                profile: result.profile,
                compiler: result.compiler,
                backend: result.backend,
                accuracy: result.accuracy,
                status: result.status,
                error: result.error,
                files: buffers.target_files[bounds.file_start..bounds.file_start + bounds.file_count],
                summary: summarize(buffers.target_functions[bounds.start..bounds.start + bounds.count])
            });
    }
}

// Union identity is (qualified_name, file), not the name alone. E1.S2 already dropped a
// same-name, different-file record inside one target, so a name that reaches the union in
// two files is a genuine declaration compiled by different targets: both records are kept
// instead of guessing which one the name means. Hits sum only when name and file agree.
fn dedupe_union(keep_start: i64, buffers: Buffers&) -> i64 {
    var index: i64 = 0;
    while index < buffers.union_hits.len {
        let name = buffers.union_hits[index].qualified_name;
        let file = buffers.union_hits[index].file;
        var line = buffers.union_hits[index].line;
        var total: i64 = 0;
        var next = index;
        while next < buffers.union_hits.len && buffers.union_hits[next].qualified_name == name
            && buffers.union_hits[next].file == file {
            total += buffers.union_hits[next].hits;
            if buffers.union_hits[next].line < line {
                line = buffers.union_hits[next].line;
            }
            next += 1;
        }
        buffers.kept.push(FunctionHit {
                qualified_name: name,
                file: file,
                line: line,
                hits: total
            });
        index = next;
    }
    return buffers.kept.len - keep_start;
}

fn append_union_groups(keep_start: i64, keep_count: i64, buffers: Buffers&) {
    var index = keep_start;
    let end = keep_start + keep_count;
    while index < end {
        let path = buffers.kept[index].file;
        let start = buffers.functions.len;
        while index < end && buffers.kept[index].file == path {
            push_coverage(buffers.functions, buffers.kept[index]);
            index += 1;
        }
        buffers.groups.push(FileGroup {
                path: path,
                start: start,
                count: buffers.functions.len - start
            });
    }
}

fn collect_union_paths(results: ProviderResult[:], group_start: i64, buffers: Buffers&) -> i64 {
    let start = buffers.paths.len;
    for result in results {
        for path in result.files {
            buffers.paths.push(path);
        }
    }
    for index in group_start..buffers.groups.len {
        buffers.paths.push(buffers.groups[index].path);
    }
    return start;
}

fn build_union_files(results: ProviderResult[:], group_start: i64, buffers: Buffers&) {
    let path_start = collect_union_paths(results, group_start, buffers);
    let path_end = buffers.paths.len;
    sort(buffers.paths[path_start..path_end]) {
        left,
        right => compare_bytes(left, right) < 0
    };
    var group_index = group_start;
    var path_index = path_start;
    while path_index < path_end {
        let path = buffers.paths[path_index];
        path_index += 1;
        while path_index < path_end && buffers.paths[path_index] == path {
            path_index += 1;
        }
        if group_index < buffers.groups.len && buffers.groups[group_index].path == path {
            let group = buffers.groups[group_index];
            let functions = buffers.functions[group.start..group.start + group.count];
            buffers.files.push(FileCoverage {
                    path: path,
                    summary: summarize(functions),
                    functions: functions
                });
            group_index += 1;
        } else {
            buffers.files.push(FileCoverage {
                    path: path,
                    functions: buffers.functions[0..0]
                });
        }
    }
}

fn finish_union(results: ProviderResult[:], buffers: Buffers&) {
    let group_start = buffers.groups.len;
    let keep_start = buffers.kept.len;
    sort(buffers.union_hits) {
        left,
        right => hit_name_less(left, right)
    };
    let keep_count = dedupe_union(keep_start, buffers);
    sort(buffers.kept[keep_start..keep_start + keep_count]) {
        left,
        right => hit_file_less(left, right)
    };
    append_union_groups(keep_start, keep_count, buffers);
    build_union_files(results, group_start, buffers);
}

fn report_incomplete(results: ProviderResult[:]) -> bool {
    for result in results {
        if result.status == TargetStatus.Incomplete || result.status == TargetStatus.Failed {
            return true;
        }
    }
    return false;
}

fn merged_accuracy(results: ProviderResult[:]) -> Accuracy {
    var exact: i64 = 0;
    var approximate: i64 = 0;
    var mixed: i64 = 0;
    for result in results {
        if result.status == TargetStatus.Failed || result.status == TargetStatus.NotRun {
            continue;
        }
        if result.accuracy == Accuracy.Exact {
            exact += 1;
        } else if result.accuracy == Accuracy.Approximate {
            approximate += 1;
        } else {
            mixed += 1;
        }
    }
    if mixed > 0 || (exact > 0 && approximate > 0) {
        return Accuracy.Mixed;
    }
    if approximate > 0 {
        return Accuracy.Approximate;
    }
    return Accuracy.Exact;
}

fn merge(results: ProviderResult[:], buffers: Buffers&) -> Report {
    assert_empty(buffers);
    let error = validate_providers(results, buffers.limits);
    if error != Error.None {
        buffers.error = error;
        return Report {
            incomplete: true,
            warnings: buffers.warnings,
            targets: buffers.targets,
            files: buffers.files,
        };
    }
    var order: i64[>..] = [];
    for index in 0..results.len {
        order.push(index);
    }
    sort(order) {
        left,
        right => result_less(results[left], results[right])
    };
    for index in order {
        merge_target(results[index], buffers);
    }
    finish_targets(results, order, buffers);
    finish_union(results, buffers);
    return Report {
        incomplete: report_incomplete(results) || buffers.error != Error.None,
        accuracy: merged_accuracy(results),
        warnings: buffers.warnings,
        summary: summarize(buffers.functions),
        targets: buffers.targets,
        files: buffers.files,
    };
}
