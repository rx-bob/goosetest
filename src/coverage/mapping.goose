// Coverage mapping turns bounded provider C symbols into source declarations without guessing.
namespace coverage;

import std;

import src.coverage.mapping_symbol;
import src.coverage.model;
import src.coverage.source_index;
import src.coverage.source_index_io;

struct SymbolCount {
    name: const u8[:] = "",
    hits: i64 = 0,
}
struct MappingLimits {
    max_symbols: i64 = 1000000,
    max_name_bytes: i64 = 4096,
    max_warnings: i64 = 1024,
}
enum MappingError {
    None,
    InvalidLimits,
    SymbolLimit,
    NameLimit,
    WarningLimit,
    NegativeHits,
    SourceIndex,
}
enum ResolutionKind {
    None,
    Found,
    Ambiguous,
    Conflict,
}
struct Resolution {
    kind: ResolutionKind = ResolutionKind.None,
    at: i64 = -1,
}
struct Range {
    start: i64 = 0,
    count: i64 = 0,
}
struct MappingCounts {
    mapped: i64 = 0,
    ignored: i64 = 0,
    ambiguous: i64 = 0,
    conflicts: i64 = 0,
}
struct MappingBuffers {
    provider_symbols_only: bool = false,
    limits: MappingLimits = MappingLimits {
        ..
    },
    functions: FunctionCoverage[>..]&,
    files: const u8[:][>..]&,
    warnings: Warning[>..]&,
    error: MappingError = MappingError.None,
}
struct MappingResult {
    functions: const FunctionCoverage[:],
    files: const u8[:][:],
    warnings: const Warning[:],
    error: MappingError = MappingError.None,
    mapped: i64 = 0,
    ignored: i64 = 0,
    ambiguous: i64 = 0,
    conflicts: i64 = 0,
}

fn mapping_limits_valid(limits: MappingLimits) -> bool {
    return limits.max_symbols >= 0 && limits.max_name_bytes >= 0 && limits.max_warnings >= 0;
}

fn mapping_finish(
    buffers: MappingBuffers&, mapped: i64, ignored: i64, ambiguous: i64, conflicts: i64
) -> MappingResult {
    return MappingResult {
        functions: buffers.functions[..],
        files: buffers.files[..],
        warnings: buffers.warnings[..],
        error: buffers.error,
        mapped: mapped,
        ignored: ignored,
        ambiguous: ambiguous,
        conflicts: conflicts,
    };
}

fn mapping_fail(buffers: MappingBuffers&, error: MappingError) {
    if buffers.error == MappingError.None {
        buffers.error = error;
    }
}

fn mapping_warn(buffers: MappingBuffers&, code: const u8[:], target: const u8[:], message: const u8[:]) -> bool {
    if buffers.warnings.len >= buffers.limits.max_warnings {
        mapping_fail(buffers, MappingError.WarningLimit);
        return false;
    }
    if code.len > buffers.limits.max_name_bytes || target.len > buffers.limits.max_name_bytes
        || message.len > buffers.limits.max_name_bytes {
        mapping_fail(buffers, MappingError.NameLimit);
        return false;
    }
    buffers.warnings.push(Warning {
            code: code,
            target: target,
            message: message,
        });
    return true;
}

fn mapping_separator(name: const u8[:]) -> i64 {
    var at = 0;
    while at + 1 < name.len {
        if name[at] == ':' && name[at + 1] == ':' {
            return at;
        }
        at += 1;
    }
    return -1;
}

fn mapping_namespace(index: SourceIndexBuffers&, entry: SourceFunction) -> const u8[:] {
    let name = source_name(index, entry);
    let separator = mapping_separator(name);
    if separator < 0 {
        return name[0..0];
    }
    return name[0..separator];
}

fn mapping_order_less(index: SourceIndexBuffers&, left: i64, right: i64) -> bool {
    let left_key = source_match_key(index, index.functions[left]);
    let right_key = source_match_key(index, index.functions[right]);
    let key_order = compare_bytes(left_key, right_key);
    if key_order != 0 {
        return key_order < 0;
    }
    let namespace_order = compare_bytes(
        mapping_namespace(index, index.functions[left]), mapping_namespace(index, index.functions[right])
    );
    if namespace_order != 0 {
        return namespace_order < 0;
    }
    let file_order = compare_bytes(index.functions[left].file, index.functions[right].file);
    if file_order != 0 {
        return file_order < 0;
    }
    return index.functions[left].line < index.functions[right].line;
}

fn mapping_key(index: SourceIndexBuffers&, order: const i64[:], at: i64) -> const u8[:] {
    return source_match_key(index, index.functions[order[at]]);
}

fn mapping_namespace_at(index: SourceIndexBuffers&, order: const i64[:], at: i64) -> const u8[:] {
    return mapping_namespace(index, index.functions[order[at]]);
}

fn mapping_lower_key(index: SourceIndexBuffers&, order: const i64[:], key: const u8[:]) -> i64 {
    var low: i64 = 0;
    var high = order.len;
    while low < high {
        let middle = (low + high) / 2;
        if compare_bytes(mapping_key(index, order, middle), key) < 0 {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return low;
}

fn mapping_upper_key(index: SourceIndexBuffers&, order: const i64[:], key: const u8[:]) -> i64 {
    var low: i64 = 0;
    var high = order.len;
    while low < high {
        let middle = (low + high) / 2;
        if compare_bytes(key, mapping_key(index, order, middle)) < 0 {
            high = middle;
        } else {
            low = middle + 1;
        }
    }
    return low;
}

fn mapping_namespace_range(
    index: SourceIndexBuffers&, order: const i64[:], start: i64, end: i64, name: const u8[:]
) -> Range {
    var low = start;
    var high = end;
    while low < high {
        let middle = (low + high) / 2;
        if compare_bytes(mapping_namespace_at(index, order, middle), name) < 0 {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    let first = low;
    high = end;
    while low < high {
        let middle = (low + high) / 2;
        if compare_bytes(name, mapping_namespace_at(index, order, middle)) < 0 {
            high = middle;
        } else {
            low = middle + 1;
        }
    }
    return Range {
        start: first,
        count: low - first,
    };
}

fn mapping_candidate(
    index: SourceIndexBuffers&, order: const i64[:], key: const u8[:], name: const u8[:]
) -> Range {
    let lower = mapping_lower_key(index, order, key);
    if lower >= order.len || compare_bytes(mapping_key(index, order, lower), key) != 0 {
        return Range {
            ..
        };
    }
    let upper = mapping_upper_key(index, order, key);
    return mapping_namespace_range(index, order, lower, upper, name);
}

fn mapping_resolve(index: SourceIndexBuffers&, order: const i64[:], symbol: ResolvedSymbol) -> Resolution {
    let minimum = if symbol.namespaced {
        symbol.namespace_name.len + 2
    } else {
        1
    };
    var end = symbol.base.len;
    while end >= minimum {
        let candidate = symbol.base[0..end];
        let range = mapping_candidate(index, order, candidate, symbol.namespace_name);
        if range.count > 1 {
            let first = index.functions[order[range.start]];
            let last = index.functions[order[range.start + range.count - 1]];
            return Resolution {
                kind: if first.file == last.file {
                    ResolutionKind.Conflict
                } else {
                    ResolutionKind.Ambiguous
                },
            };
        }
        if range.count == 1 {
            return Resolution {
                kind: ResolutionKind.Found,
                at: order[range.start],
            };
        }
        var next = end;
        while next > 0 && symbol.base[next - 1] != '_' {
            next -= 1;
        }
        if next == 0 {
            break;
        }
        end = next - 1;
    }
    return Resolution {
        ..
    };
}

fn mapping_output_less(index: SourceIndexBuffers&, left: i64, right: i64) -> bool {
    let left_name = source_name(index, index.functions[left]);
    let right_name = source_name(index, index.functions[right]);
    let name_order = compare_bytes(left_name, right_name);
    if name_order != 0 {
        return name_order < 0;
    }
    let file_order = compare_bytes(index.functions[left].file, index.functions[right].file);
    if file_order != 0 {
        return file_order < 0;
    }
    return index.functions[left].line < index.functions[right].line;
}

fn mapping_emit(index: SourceIndexBuffers&, buffers: MappingBuffers&, hits: const i64[:]) {
    var output: i64[>..] = [];
    var at = 0;
    while at < index.functions.len {
        if hits[at] >= 0 || !buffers.provider_symbols_only {
            output.push(at);
        }
        at += 1;
    }
    sort(output) {
        left,
        right => mapping_output_less(index, left, right)
    };
    at = 0;
    while at < output.len {
        let entry = index.functions[output[at]];
        let count = max(0, hits[output[at]]);
        buffers.functions.push(FunctionCoverage {
                qualified_name: source_name(index, entry),
                line: entry.line,
                hits: count,
                covered: count > 0,
            });
        buffers.files.push(entry.file);
        at += 1;
    }
}

fn mapping_prepare(index: SourceIndexBuffers&, order: i64[>..]&, hits: i64[>..]&) {
    var at = 0;
    while at < index.functions.len {
        order.push(at);
        hits.push(-1);
        at += 1;
    }
}

fn mapping_apply_symbol(
    index: SourceIndexBuffers&,
    order: const i64[:],
    buffers: MappingBuffers&,
    symbol: SymbolCount,
    hits: i64[>..]&,
    counts: MappingCounts&,
) {
    if symbol.name.len > buffers.limits.max_name_bytes {
        mapping_fail(buffers, MappingError.NameLimit);
        return;
    }
    if symbol.hits < 0 {
        mapping_fail(buffers, MappingError.NegativeHits);
        return;
    }
    let normalized = mapping_normalize(symbol.name);
    if !normalized.valid {
        counts.ignored += 1;
        return;
    }
    let resolution = mapping_resolve(index, order, normalized);
    if resolution.kind == ResolutionKind.Found {
        hits[resolution.at] = max(0, hits[resolution.at]) + symbol.hits;
        counts.mapped += 1;
    } else if resolution.kind == ResolutionKind.Ambiguous {
        if mapping_warn(
            buffers,
            "coverage_symbol_ambiguous",
            symbol.name,
            "C symbol matched multiple declarations",
        ) {
            counts.ambiguous += 1;
        }
    } else if resolution.kind == ResolutionKind.Conflict {
        if mapping_warn(
            buffers,
            "coverage_symbol_conflict",
            symbol.name,
            "C symbol matched conflicting declaration locations",
        ) {
            counts.conflicts += 1;
        }
    } else {
        counts.ignored += 1;
    }
}

fn map(symbols: const SymbolCount[:], index: SourceIndexBuffers&, buffers: MappingBuffers&) -> MappingResult {
    assert(buffers.functions.len == 0);
    assert(buffers.files.len == 0);
    assert(buffers.warnings.len == 0);
    if buffers.error != MappingError.None {
        return mapping_finish(buffers, 0, 0, 0, 0);
    }
    if !mapping_limits_valid(buffers.limits) {
        mapping_fail(buffers, MappingError.InvalidLimits);
        return mapping_finish(buffers, 0, 0, 0, 0);
    }
    if index.error != SourceIndexError.None {
        mapping_fail(buffers, MappingError.SourceIndex);
        return mapping_finish(buffers, 0, 0, 0, 0);
    }
    if symbols.len > buffers.limits.max_symbols {
        mapping_fail(buffers, MappingError.SymbolLimit);
        return mapping_finish(buffers, 0, 0, 0, 0);
    }
    var order: i64[>..] = [];
    var hits: i64[>..] = [];
    mapping_prepare(index, order, hits);
    sort(order) {
        left,
        right => mapping_order_less(index, left, right)
    };
    var counts = MappingCounts {
        ..
    };
    var at = 0;
    while at < symbols.len && buffers.error == MappingError.None {
        mapping_apply_symbol(index, order[..], buffers, symbols[at], hits, counts);
        at += 1;
    }
    if buffers.error == MappingError.None {
        mapping_emit(index, buffers, hits[..]);
    }
    return mapping_finish(buffers, counts.mapped, counts.ignored, counts.ambiguous, counts.conflicts);
}
