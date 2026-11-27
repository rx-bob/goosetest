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

fn build_index(project: const u8[:], files: const u8[:][:], buffers: SourceIndexBuffers&) -> SourceIndexError {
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
        source_read_file(project_fd, files[index], buffers);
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
