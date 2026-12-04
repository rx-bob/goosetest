// Compiled-file denominator comes from generated C gs_file declarations, filtered to project production sources.
namespace coverage;

import std;

import src.coverage.model;

enum CompiledScanError {
    None,
    InvalidLimits,
    SourceLimit,
    FileLimit,
    PathLimit,
    WarningLimit,
    Malformed,
}

struct CompiledLimits {
    max_source_bytes: i64 = 268435456,
    max_log_bytes: i64 = 1048576,
    max_log_entries: i64 = 4096,
    max_files: i64 = 65536,
    max_path_bytes: i64 = 4096,
    max_warnings: i64 = 1024,
}
struct CompiledInput {
    project: const u8[:],
    entry: const u8[:],
    test_roots: const(const u8[:])[:],
    target: const u8[:] = "",
    configured: bool = false,
}
struct CompiledSpan {
    offset: i64 = 0,
    length: i64 = 0,
}
struct CompiledBuffers {
    limits: CompiledLimits = CompiledLimits {
        ..
    },
    paths: u8[>..]&,
    spans: CompiledSpan[>..]&,
    files: const u8[:][>..]&,
    warnings: Warning[>..]&,
    targets: u8[>..]&,
    error: CompiledScanError = CompiledScanError.None,
}

let COMPILED_MARKER = "static const char gs_file";

fn compiled_limits_valid(limits: CompiledLimits) -> bool {
    return limits.max_source_bytes >= 0 && limits.max_log_bytes >= 0
        && limits.max_log_entries >= 0 && limits.max_files >= 0
        && limits.max_path_bytes >= 0 && limits.max_warnings >= 0;
}

fn compiled_warn(buffers: CompiledBuffers&, target: const u8[:], code: const u8[:], message: const u8[:]) {
    if buffers.warnings.len >= buffers.limits.max_warnings {
        buffers.error = CompiledScanError.WarningLimit;
        return;
    }
    let offset = buffers.targets.len;
    buffers.targets.append(target);
    buffers.warnings.push(Warning {
            code: code,
            target: buffers.targets[offset..],
            message: message
        });
}

fn compiled_starts_with(value: const u8[:], prefix: const u8[:]) -> bool {
    if value.len < prefix.len {
        return false;
    }
    var index = 0;
    while index < prefix.len {
        if value[index] != prefix[index] {
            return false;
        }
        index += 1;
    }
    return true;
}

fn compiled_ends_with(value: const u8[:], suffix: const u8[:]) -> bool {
    if value.len < suffix.len {
        return false;
    }
    let start = value.len - suffix.len;
    var index = 0;
    while index < suffix.len {
        if value[start + index] != suffix[index] {
            return false;
        }
        index += 1;
    }
    return true;
}

fn compiled_trim_trailing(path: const u8[:]) -> const u8[:] {
    var end = path.len;
    while end > 0 && path[end - 1] == '/' {
        end -= 1;
    }
    return path[..end];
}

fn compiled_trim_leading(path: const u8[:]) -> const u8[:] {
    var start = 0;
    while start + 1 < path.len && path[start] == '.' && path[start + 1] == '/' {
        start += 2;
    }
    return path[start..];
}

fn compiled_project_slice(raw: const u8[:], project: const u8[:]) -> const u8[:] {
    if raw.len == 0 {
        return "";
    }
    if raw[0] == '/' {
        if project.len == 0 || project[0] != '/' {
            return "";
        }
        let root = compiled_trim_trailing(project);
        if root.len == 0 {
            return raw[1..];
        }
        if raw.len > root.len && raw[root.len] == '/' && compiled_starts_with(raw, root) {
            return raw[root.len + 1..];
        }
        return "";
    }
    let root = compiled_trim_trailing(compiled_trim_leading(project));
    if root.len == 0 || (root.len == 1 && root[0] == '.') {
        return raw;
    }
    if raw.len > root.len && raw[root.len] == '/' && compiled_starts_with(raw, root) {
        return raw[root.len + 1..];
    }
    return raw;
}

fn compiled_normalize(raw: const u8[:], project: const u8[:], out: u8[>..]&, limit: i64) -> i64 {
    let source = compiled_project_slice(raw, project);
    if source.len == 0 {
        return 1;
    }
    var index = 0;
    while index < source.len {
        while index < source.len && source[index] == '/' {
            index += 1;
        }
        if index >= source.len {
            break;
        }
        let start = index;
        while index < source.len && source[index] != '/' {
            index += 1;
        }
        let part = source[start..index];
        if part == "." {
            continue;
        }
        if part == ".." {
            if out.len == 0 {
                return 1;
            }
            let dropped = out.pop();
            while out.len > 0 && out[out.len - 1] != '/' {
                let removed = out.pop();
            }
            if out.len > 0 {
                let separator = out.pop();
            }
            continue;
        }
        if out.len > 0 {
            if out.len + 1 > limit {
                return -1;
            }
            out.push('/');
        }
        if out.len + part.len > limit {
            return -1;
        }
        out.append(part);
    }
    return if out.len == 0 {
        1
    } else {
        0
    };
}

fn compiled_component(path: const u8[:], name: const u8[:]) -> bool {
    var index = 0;
    while index < path.len {
        while index < path.len && path[index] == '/' {
            index += 1;
        }
        let start = index;
        while index < path.len && path[index] != '/' {
            index += 1;
        }
        if path[start..index] == name {
            return true;
        }
    }
    return false;
}

fn compiled_under(path: const u8[:], root: const u8[:]) -> bool {
    let base = compiled_trim_trailing(compiled_trim_leading(root));
    if base.len == 0 {
        return false;
    }
    if path.len < base.len {
        return false;
    }
    if !compiled_starts_with(path, base) {
        return false;
    }
    return path.len == base.len || path[base.len] == '/';
}

fn compiled_excluded(path: const u8[:], input: CompiledInput) -> bool {
    if compiled_component(path, "goosetest_generated") || compiled_component(path, "test_support")
        || compiled_component(path, ".goosetest_runner.goose") {
        return true;
    }
    if !input.configured && (compiled_under(path, "test") || compiled_under(path, "integration")) {
        return true;
    }
    for root in input.test_roots {
        if compiled_under(path, root) {
            return true;
        }
    }
    return false;
}

fn compiled_consider(raw: const u8[:], input: CompiledInput, buffers: CompiledBuffers&) {
    var relative: u8[>..] = [];
    let status = compiled_normalize(raw, input.project, relative, buffers.limits.max_path_bytes);
    if status < 0 {
        buffers.error = CompiledScanError.PathLimit;
        return;
    }
    if status > 0 {
        return;
    }
    if !compiled_ends_with(relative, ".goose") {
        return;
    }
    if compiled_excluded(relative, input) {
        return;
    }
    let offset = buffers.paths.len;
    buffers.paths.append(relative);
    buffers.spans.push(CompiledSpan {
            offset: offset,
            length: relative.len
        });
}

fn compiled_space(byte: u8) -> bool {
    return byte == ' ' || byte == '\t';
}

fn compiled_hex(byte: u8) -> i64 {
    if byte >= '0' && byte <= '9' {
        return byte - '0';
    }
    if byte >= 'a' && byte <= 'f' {
        return byte - 'a' + 10;
    }
    if byte >= 'A' && byte <= 'F' {
        return byte - 'A' + 10;
    }
    return -1;
}

fn compiled_malformed(target: const u8[:], buffers: CompiledBuffers&) -> i64 {
    compiled_warn(buffers, target, "compiled_files_malformed", "malformed gs_file declaration");
    if buffers.error == CompiledScanError.None {
        buffers.error = CompiledScanError.Malformed;
    }
    return -1;
}

fn compiled_decode(text: const u8[:], start: i64, target: const u8[:], buffers: CompiledBuffers&,
    raw: u8[>..]&) -> i64 {
    var index = start;
    loop {
        if index >= text.len {
            return compiled_malformed(target, buffers);
        }
        let byte = text[index];
        if byte == '"' {
            return index + 1;
        }
        if byte == '\\' {
            if index + 1 >= text.len {
                return compiled_malformed(target, buffers);
            }
            let escape = text[index + 1];
            if escape == '"' || escape == '\\' {
                raw.push(escape);
                index += 2;
            } else if escape == 'x' {
                if index + 3 >= text.len {
                    return compiled_malformed(target, buffers);
                }
                let high = compiled_hex(text[index + 2]);
                let low = compiled_hex(text[index + 3]);
                if high < 0 || low < 0 {
                    return compiled_malformed(target, buffers);
                }
                let decoded = high * 16 + low;
                if decoded == 0 {
                    return compiled_malformed(target, buffers);
                }
                raw.push(decoded as u8);
                index += 4;
            } else {
                return compiled_malformed(target, buffers);
            }
        } else {
            if byte == 0 || byte == '\n' || byte == '\r' {
                return compiled_malformed(target, buffers);
            }
            raw.push(byte);
            index += 1;
        }
        if raw.len > buffers.limits.max_path_bytes {
            buffers.error = CompiledScanError.PathLimit;
            return -1;
        }
    }
}

fn compiled_parse(text: const u8[:], start: i64, input: CompiledInput, buffers: CompiledBuffers&) -> i64 {
    var index = start + COMPILED_MARKER.len;
    let digits = index;
    while index < text.len && text[index] >= '0' && text[index] <= '9' {
        index += 1;
    }
    if index == digits {
        return compiled_malformed(input.target, buffers);
    }
    while index < text.len && compiled_space(text[index]) {
        index += 1;
    }
    if index + 2 >= text.len || text[index] != '[' || text[index + 1] != ']' {
        return compiled_malformed(input.target, buffers);
    }
    index += 2;
    while index < text.len && compiled_space(text[index]) {
        index += 1;
    }
    if index >= text.len || text[index] != '=' {
        return compiled_malformed(input.target, buffers);
    }
    index += 1;
    while index < text.len && compiled_space(text[index]) {
        index += 1;
    }
    if index >= text.len || text[index] != '"' {
        return compiled_malformed(input.target, buffers);
    }
    var raw: u8[>..] = [];
    index = compiled_decode(text, index + 1, input.target, buffers, raw);
    if index < 0 {
        return -1;
    }
    while index < text.len && compiled_space(text[index]) {
        index += 1;
    }
    if index >= text.len || text[index] != ';' {
        return compiled_malformed(input.target, buffers);
    }
    index += 1;
    compiled_consider(raw, input, buffers);
    return index;
}

fn compiled_find(text: const u8[:], start: i64) -> i64 {
    if COMPILED_MARKER.len == 0 || start < 0 {
        return -1;
    }
    var index = start;
    while index + COMPILED_MARKER.len <= text.len {
        if (index == 0 || text[index - 1] == '\n')
            && text[index] == COMPILED_MARKER[0]
            && text[index..index + COMPILED_MARKER.len] == COMPILED_MARKER {
            return index;
        }
        index += 1;
    }
    return -1;
}

fn compiled_add_entry(input: CompiledInput, buffers: CompiledBuffers&) {
    if input.entry.len == 0 {
        return;
    }
    var relative: u8[>..] = [];
    let status = compiled_normalize(input.entry, input.project, relative, buffers.limits.max_path_bytes);
    if status < 0 {
        buffers.error = CompiledScanError.PathLimit;
        return;
    }
    if status > 0 {
        return;
    }
    if !compiled_ends_with(relative, ".goose") {
        return;
    }
    if compiled_excluded(relative, input) {
        return;
    }
    let offset = buffers.paths.len;
    buffers.paths.append(relative);
    buffers.spans.push(CompiledSpan {
            offset: offset,
            length: relative.len
        });
}

fn compiled_span_path(paths: u8[>..]&, span: CompiledSpan) -> const u8[:] {
    return paths[span.offset..span.offset + span.length];
}

fn compiled_build_files(buffers: CompiledBuffers&) {
    var index = 0;
    while index < buffers.spans.len && buffers.error == CompiledScanError.None {
        let span = buffers.spans[index];
        buffers.files.push(compiled_span_path(buffers.paths, span));
        index += 1;
    }
    if buffers.error != CompiledScanError.None {
        return;
    }
    sort(buffers.files) {
        left,
        right => compare_bytes(left, right) < 0
    };
    var write = 0;
    var read = 0;
    while read < buffers.files.len {
        if write == 0 || buffers.files[write - 1] != buffers.files[read] {
            buffers.files[write] = buffers.files[read];
            write += 1;
        }
        read += 1;
    }
    while buffers.files.len > write {
        let dropped = buffers.files.pop();
    }
    if buffers.files.len > buffers.limits.max_files {
        buffers.error = CompiledScanError.FileLimit;
    }
}

fn scan_compiled(text: const u8[:], input: CompiledInput, buffers: CompiledBuffers&) -> CompiledScanError {
    if !compiled_limits_valid(buffers.limits) {
        buffers.error = CompiledScanError.InvalidLimits;
        return buffers.error;
    }
    if text.len > buffers.limits.max_source_bytes {
        compiled_warn(buffers, input.target, "compiled_files_oversize",
            "generated C exceeds the coverage source budget");
        if buffers.error == CompiledScanError.None {
            buffers.error = CompiledScanError.SourceLimit;
        }
        return buffers.error;
    }
    var cursor = 0;
    while cursor < text.len && buffers.error == CompiledScanError.None {
        let found = compiled_find(text, cursor);
        if found < 0 {
            break;
        }
        let next = compiled_parse(text, found, input, buffers);
        cursor = if next > found {
            next
        } else {
            found + 1
        };
    }
    if buffers.error == CompiledScanError.None {
        compiled_add_entry(input, buffers);
    }
    if buffers.error == CompiledScanError.None {
        compiled_build_files(buffers);
    }
    return buffers.error;
}
