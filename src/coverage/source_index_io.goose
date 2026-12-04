// Source index IO reads each compiled file once; duplicate match keys are marked, never silently merged.
namespace coverage;

import std;

import src.coverage.model;
import src.coverage.source_index;
import src.platform.filesystem;

fn source_name(buffers: SourceIndexBuffers&, entry: SourceFunction) -> const u8[:] {
    return buffers.names[entry.qualified_name.offset..entry.qualified_name.offset + entry.qualified_name.length];
}

fn source_match_key(buffers: SourceIndexBuffers&, entry: SourceFunction) -> const u8[:] {
    return buffers.names[entry.match_key.offset..entry.match_key.offset + entry.match_key.length];
}

fn source_order_less(buffers: SourceIndexBuffers&, left: i64, right: i64) -> bool {
    let left_key = source_match_key(buffers, buffers.functions[left]);
    let right_key = source_match_key(buffers, buffers.functions[right]);
    let order = compare_bytes(left_key, right_key);
    if order != 0 {
        return order < 0;
    }
    let file_order = compare_bytes(buffers.functions[left].file, buffers.functions[right].file);
    if file_order != 0 {
        return file_order < 0;
    }
    return buffers.functions[left].line < buffers.functions[right].line;
}

fn finish_index(buffers: SourceIndexBuffers&) -> SourceIndexError {
    if buffers.error != SourceIndexError.None {
        return buffers.error;
    }
    var order: i64[>..] = [];
    var index = 0;
    while index < buffers.functions.len {
        order.push(index);
        index += 1;
    }
    sort(order) {
        left,
        right => source_order_less(buffers, left, right)
    };
    var at = 0;
    while at < order.len && buffers.error == SourceIndexError.None {
        var end = at + 1;
        while end < order.len
            && source_match_key(buffers, buffers.functions[order[at]])
            == source_match_key(buffers, buffers.functions[order[end]]) {
            end += 1;
        }
        if end - at > 1 {
            var same_file = true;
            var check = at + 1;
            while check < end {
                if buffers.functions[order[check]].file != buffers.functions[order[at]].file {
                    same_file = false;
                    break;
                }
                check += 1;
            }
            let code = if same_file {
                "source_index_duplicate"
            } else {
                "source_index_ambiguous"
            };
            let message = if same_file {
                "duplicate function match key"
            } else {
                "ambiguous function match key across files"
            };
            var mark = at;
            while mark < end {
                buffers.functions[order[mark]].duplicate = true;
                mark += 1;
            }
            source_warn(buffers, buffers.functions[order[at]].file, code, message);
        }
        at = end;
    }
    return buffers.error;
}

fn source_read_path(
    project_fd: i32, path: const u8[:], out: u8[>..]&, budget: i64, buffers: SourceIndexBuffers&
) -> i32 {
    if path.len == 0 || path[0] == '/' || path[path.len - 1] == '/' {
        source_fail(buffers, SourceIndexError.Path, path, 0, 0);
        return -1;
    }
    var at = 0;
    var parent = project_fd;
    var current: i64 = 0;
    var result: i32 = 0;
    while at < path.len && buffers.error == SourceIndexError.None {
        var end = at;
        while end < path.len && path[end] != '/' {
            end += 1;
        }
        let segment = path[at..end];
        if segment.len == 0 || segment == "." || segment == ".." {
            source_fail(buffers, SourceIndexError.Path, path, 0, 0);
            break;
        }
        if end == path.len {
            result = filesystem::read(parent, segment, out, budget);
            break;
        }
        let entry = filesystem::kind(parent, segment);
        if entry == filesystem::SYMLINK {
            source_fail(buffers, SourceIndexError.Path, path, 0, 0);
            break;
        }
        if entry < 0 {
            source_fail(buffers, SourceIndexError.Inspect, path, 0, 0);
            break;
        }
        if entry != filesystem::DIRECTORY {
            source_fail(buffers, SourceIndexError.Path, path, 0, 0);
            break;
        }
        let next = filesystem::open_directory(parent, segment);
        if next < 0 {
            source_fail(buffers, SourceIndexError.Open, path, 0, 0);
            break;
        }
        if current > 0 {
            let closed = filesystem::close_directory(current);
            if closed < 0 {
                source_fail(buffers, SourceIndexError.Close, path, 0, 0);
            }
        }
        current = next;
        parent = filesystem::directory_fd(next);
        if parent < 0 {
            source_fail(buffers, SourceIndexError.Open, path, 0, 0);
            break;
        }
        at = end + 1;
    }
    if current > 0 {
        let closed = filesystem::close_directory(current);
        if closed < 0 && buffers.error == SourceIndexError.None {
            source_fail(buffers, SourceIndexError.Close, path, 0, 0);
        }
    }
    return result;
}

fn source_read_file(project_fd: i32, path: const u8[:], buffers: SourceIndexBuffers&) {
    let remaining = buffers.limits.syntax.max_total_bytes - buffers.scanned_bytes;
    if remaining < 0 {
        source_fail(buffers, SourceIndexError.TotalBytes, path, 1, 1);
        return;
    }
    let budget = if remaining < buffers.limits.syntax.max_file_bytes {
        remaining
    } else {
        buffers.limits.syntax.max_file_bytes
    };
    var content: u8[>..] = [];
    let result = source_read_path(project_fd, path, content, budget, buffers);
    if buffers.error != SourceIndexError.None {
        return;
    }
    if result == filesystem::READ_LIMIT {
        let error = if remaining < buffers.limits.syntax.max_file_bytes {
            SourceIndexError.TotalBytes
        } else {
            SourceIndexError.FileBytes
        };
        source_fail(buffers, error, path, 1, 1);
        return;
    }
    if result < 0 {
        source_fail(buffers, SourceIndexError.Read, path, 0, 0);
        return;
    }
    scan_source(path, content[..], buffers);
}

let NO_INDEXED_FILES: const u8[:][0] = [];

fn build_index(project: const u8[:], files: const u8[:][:], buffers: SourceIndexBuffers&,
    indexed: const(const u8[:])[:] = NO_INDEXED_FILES) -> SourceIndexError {
    if buffers.error != SourceIndexError.None {
        return buffers.error;
    }
    if !source_limits_valid(buffers.limits) {
        source_fail(buffers, SourceIndexError.InvalidLimits, project, 0, 0);
        return buffers.error;
    }
    if files.len > buffers.limits.max_files {
        source_fail(buffers, SourceIndexError.FileLimit, project, 0, 0);
        return buffers.error;
    }
    if files.len == 0 {
        return finish_index(buffers);
    }
    let project_fd = filesystem::open_project(project);
    if project_fd < 0 {
        source_fail(buffers, SourceIndexError.Project, project, 0, 0);
        return buffers.error;
    }
    var index = 0;
    while index < files.len && buffers.error == SourceIndexError.None {
        if !contains(indexed, files[index]) {
            source_read_file(project_fd, files[index], buffers);
        }
        index += 1;
    }
    let closed = filesystem::close_project(project_fd);
    if closed < 0 && buffers.error == SourceIndexError.None {
        source_fail(buffers, SourceIndexError.Close, project, 0, 0);
    }
    if buffers.error == SourceIndexError.None {
        finish_index(buffers);
    }
    return buffers.error;
}

// The compiler only emits gs_file for paths used by runtime checks. Walk the
// runner's local imports too, including modules whose functions were all inlined.
fn enqueue_imports(source: const u8[:], parent: const u8[:], pending: const u8[:][>..]&,
    storage: u8[>..]&, index: SourceIndexBuffers&, tokens: const discovery::Token[:]) -> bool {
    var at = 0;
    while at < tokens.len {
        if tokens[at].mate > at {
            at = tokens[at].mate + 1;
            continue;
        }
        if source_text(source, tokens, at) != "import" {
            at += 1;
            continue;
        }
        at = source_skip_comments(tokens, at + 1);
        var path: u8[>..] = [];
        if source_text(source, tokens, at) == "." {
            path.append(parent);
            at = source_skip_comments(tokens, at + 1);
        }
        while at < tokens.len && tokens[at].kind == discovery::TokenKind.Identifier {
            path.append(source_text(source, tokens, at));
            at = source_skip_comments(tokens, at + 1);
            if source_text(source, tokens, at) != "." {
                break;
            }
            path.push('/');
            at = source_skip_comments(tokens, at + 1);
        }
        if source_text(source, tokens, at) == ";" {
            path.append(".goose");
            if !contains(pending, path[..]) {
                if pending.len >= index.limits.max_files {
                    return false;
                }
                let offset = storage.len;
                storage.append(path);
                pending.push(storage[offset..]);
            }
        }
    }
    return true;
}

fn scan_local_imports(preamble: const u8[:], input: CompiledInput, compiled: CompiledBuffers&,
    index: SourceIndexBuffers&, indexed: const u8[:][>..]&) -> bool {
    var pending: const u8[:][>..] = [];
    var header: discovery::Token[>..] = [];
    if discovery::lex(preamble, header, index.limits.syntax).issue != discovery::SyntaxIssue.None
        || !enqueue_imports(preamble, "", pending, compiled.paths, index, header) {
        return false;
    }
    var root: u8[>..] = [];
    if filesystem::canonical(input.project, root) != 0 {
        return false;
    }
    let directory = filesystem::open_project(root);
    if directory < 0 {
        return false;
    }
    var ok = true;
    var total = 0;
    var at = 0;
    while ok && at < pending.len {
        let path = pending[at];
        at += 1;
        var absolute: u8[>..] = [];
        let resolved = filesystem::canonical(str(root, "/", path), absolute);
        if filesystem::missing(resolved) != 0 {
            continue;
        }
        if resolved != 0 {
            ok = false;
            break;
        }
        let local = compiled_project_slice(absolute, root);
        if local.len == 0 || local != path {
            continue;
        }
        compiled_consider(path, input, compiled);
        var source: u8[>..] = [];
        let budget = min(index.limits.syntax.max_file_bytes, index.limits.syntax.max_total_bytes - total);
        let result = source_read_path(directory, path, source, budget, index);
        var tokens: discovery::Token[>..] = [];
        if result != 0 || index.error != SourceIndexError.None
            || discovery::lex(source, tokens, index.limits.syntax).issue != discovery::SyntaxIssue.None {
            ok = false;
            break;
        }
        total += source.len;
        var start = path.len;
        while start > 0 && path[start - 1] != '/' {
            start -= 1;
        }
        if !compiled_excluded(path, input) {
            var file_namespace: u8[>..] = [];
            source_walk(tokens, source, file_namespace, path, index);
            index.scanned_bytes += source.len;
            indexed.push(path);
        }
        ok = index.error == SourceIndexError.None
            && enqueue_imports(source, path[..start], pending, compiled.paths, index, tokens);
    }
    let closed = filesystem::close_project(directory);
    return ok && closed == 0 && compiled.error == CompiledScanError.None;
}
