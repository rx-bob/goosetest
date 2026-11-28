// GNU gcov provider: bounded profile placement, scan, cleanup, pairing cleanup, and detection.
namespace coverage;

import os;

import src.coverage.model;
import src.coverage.provider;
import src.platform.process;

struct GcovScanLimits {
    max_files: i64 = 4096,
    max_dirs: i64 = 1024,
    max_depth: i64 = 4,
    max_bytes: i64 = 1048576,
}
enum GcovStatus {
    Unprobed,
    Ready,
    Missing,
    NotGnu,
    Cancelled,
}
struct GcovDetection {
    status: GcovStatus = GcovStatus.Unprobed,
    tool: u8[..4096] = [],
    cancel_signal: i32 = 0,
}
enum GcovScanError {
    None,
    MissingDirectory,
    ReadFailure,
    DirectoryLimit,
    FileLimit,
    ByteLimit,
}

fn gcov_failure_text(status: GcovStatus) -> const u8[:] {
    match status {
        Unprobed => {
            return "";
        },
        Ready => {
            return "";
        },
        Missing => {
            return "gcov is unavailable for the selected C compiler";
        },
        NotGnu => {
            return "gcov is not GNU gcov";
        },
        Cancelled => {
            return "gcov probe was cancelled";
        },
    }
}

fn gcov_scan_text(error: GcovScanError) -> const u8[:] {
    match error {
        None => {
            return "";
        },
        MissingDirectory => {
            return "gcov profile directory is missing";
        },
        ReadFailure => {
            return "gcov profile directory is unreadable";
        },
        DirectoryLimit => {
            return "gcov profile directory count exceeds the limit";
        },
        FileLimit => {
            return "gcov profile count exceeds the limit";
        },
        ByteLimit => {
            return "gcov profile path bytes exceed the limit";
        },
    }
}

fn gcov_strip_margin() -> i64 {
    return 16;
}

fn gcov_strip_minimum() -> i64 {
    return 64;
}

fn gcov_path_depth(path: const u8[:]) -> i64 {
    var depth: i64 = 0;
    var in_component = false;
    for byte in path {
        if byte == '/' {
            if in_component {
                depth += 1;
                in_component = false;
            }
        } else {
            in_component = true;
        }
    }
    if in_component {
        depth += 1;
    }
    return depth;
}

fn gcov_strip(object_directory: const u8[:]) -> i64 {
    let derived = gcov_path_depth(object_directory) + gcov_strip_margin();
    let minimum = gcov_strip_minimum();
    if derived > minimum {
        return derived;
    }
    return minimum;
}

fn gcov_test_environment(root: const u8[:], object_directory: const u8[:],
    entries: const u8[:][>..]&, storage: u8[>..]&) -> bool {
    if root.len == 0 || root.len > 4000 || object_directory.len == 0 {
        return false;
    }
    let base = entries.len;
    let prefix_start = storage.len;
    storage.append("GCOV_PREFIX=");
    storage.append(root);
    storage.append("/profiles");
    entries.push(storage[prefix_start..]);
    let strip_start = storage.len;
    storage.append("GCOV_PREFIX_STRIP=");
    storage.append(str(gcov_strip(object_directory))[..]);
    entries.push(storage[strip_start..]);
    return entries.len == base + 2;
}

fn gcov_suffix(name: const u8[:], suffix: const u8[:]) -> bool {
    return name.len >= suffix.len && name[name.len - suffix.len..] == suffix;
}

fn gcov_walk_level(storage: u8[>..]&, level: const u8[:][:], suffix: const u8[:],
    next: const u8[:][>..]&, spans: i64[>..]&, limits: GcovScanLimits) -> GcovScanError {
    var position: i64 = 0;
    while position < level.len {
        let directory = level[position];
        position += 1;
        var listing: u8[>..] = [];
        if !list_dir(directory, listing) {
            return GcovScanError.ReadFailure;
        }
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
            let path = str(directory, "/", name);
            if path.len > 4096 {
                return GcovScanError.ByteLimit;
            }
            if is_dir(path[..]) {
                if next.len >= limits.max_dirs {
                    return GcovScanError.DirectoryLimit;
                }
                if storage.len + path.len > limits.max_bytes {
                    return GcovScanError.ByteLimit;
                }
                let dir_start = storage.len;
                storage.append(path[..]);
                next.push(storage[dir_start..]);
                continue;
            }
            if !gcov_suffix(name, suffix) || !file_exists(path[..]) {
                continue;
            }
            if spans.len / 2 >= limits.max_files {
                return GcovScanError.FileLimit;
            }
            if storage.len + path.len > limits.max_bytes {
                return GcovScanError.ByteLimit;
            }
            spans.push(storage.len);
            storage.append(path[..]);
            spans.push(path.len);
        }
    }
    return GcovScanError.None;
}

fn gcov_publish(storage: u8[>..]&, spans: i64[:], files: const u8[:][>..]&) -> GcovScanError {
    var order: i64[>..] = [];
    for index in 0..spans.len / 2 {
        order.push(index);
    }
    sort(order) {
        left,
        right => compare_bytes(storage[spans[left * 2]..spans[left * 2] + spans[left * 2 + 1]],
            storage[spans[right * 2]..spans[right * 2] + spans[right * 2 + 1]]) < 0
    };
    for index in order {
        let start = spans[index * 2];
        files.push(storage[start..start + spans[index * 2 + 1]]);
    }
    return GcovScanError.None;
}

fn gcov_scan_matching(root: const u8[:], suffix: const u8[:], storage: u8[>..]&,
    files: const u8[:][>..]&, limits: GcovScanLimits) -> GcovScanError {
    if root.len == 0 || root.len > 4096 || !is_dir(root) {
        return GcovScanError.MissingDirectory;
    }
    var spans: i64[>..] = [];
    var level: const u8[:][>..] = [];
    level.push(root);
    var depth: i64 = 0;
    while level.len > 0 && depth <= limits.max_depth {
        var next: const u8[:][>..] = [];
        let error = gcov_walk_level(storage, level[..], suffix, next, spans, limits);
        if error != GcovScanError.None {
            return error;
        }
        level = copy(next);
        depth += 1;
    }
    return gcov_publish(storage, spans[..], files);
}

fn gcov_scan_limited(root: const u8[:], storage: u8[>..]&, files: const u8[:][>..]&,
    limits: GcovScanLimits) -> GcovScanError {
    return gcov_scan_matching(root, ".gcda", storage, files, limits);
}

fn gcov_scan(root: const u8[:], storage: u8[>..]&, files: const u8[:][>..]&) -> GcovScanError {
    return gcov_scan_limited(root, storage, files, GcovScanLimits {
            ..
        });
}

fn gcov_clean(root: const u8[:]) -> bool {
    if root.len == 0 || root.len > 4096 || !is_dir(root) {
        return true;
    }
    var storage: u8[>..] = [];
    var files: const u8[:][>..] = [];
    if gcov_scan(root, storage, files) != GcovScanError.None {
        return false;
    }
    for path in files {
        if !delete_file(path) {
            return false;
        }
    }
    return true;
}

fn gcov_pairs_clean(directory: const u8[:], limit: i64) -> bool {
    if directory.len == 0 || directory.len > 4096 {
        return false;
    }
    if !is_dir(directory) {
        return true;
    }
    var listing: u8[>..] = [];
    if !list_dir(directory, listing) {
        return false;
    }
    var removed: i64 = 0;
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
        let path = str(directory, "/", name);
        if is_dir(path[..]) {
            continue;
        }
        if removed >= limit {
            return false;
        }
        if !delete_file(path[..]) {
            return false;
        }
        removed += 1;
    }
    return true;
}

fn gcov_sibling(compiler: const u8[:], output: u8[>..]&) -> bool {
    var slash: i64 = -1;
    for index in 0..compiler.len {
        if compiler[index] == '/' {
            slash = index;
        }
    }
    if slash < 0 {
        return false;
    }
    let name = compiler[slash + 1..];
    if name.len < 3 || name[0..3] != "gcc" {
        return false;
    }
    let candidate = str(compiler[0..slash], "/gcov", name[3..]);
    if !file_exists(candidate[..]) {
        return false;
    }
    output.append(candidate[..]);
    return true;
}

fn gcov_matches(tool: const u8[:], project: const u8[:], scratch: const u8[:],
    limits: process::Limits, detection: GcovDetection&) -> bool {
    if tool.len == 0 || scratch.len == 0 {
        return false;
    }
    var text: u8[>..] = [];
    let probed = tool_version(tool, project, scratch, "gcov-version.txt", limits, text);
    if probed.outcome == ProbeOutcome.Cancelled {
        detection.status = GcovStatus.Cancelled;
        detection.cancel_signal = probed.signal;
        return false;
    }
    if probed.outcome != ProbeOutcome.Completed {
        return false;
    }
    if classify_version(text[..]) != Backend.Gcov {
        return false;
    }
    detection.status = GcovStatus.Ready;
    detection.tool.append(tool);
    return true;
}

fn gcov_resolve_in(compiler: const u8[:], search_path: const u8[:], project: const u8[:],
    scratch: const u8[:], limits: process::Limits, detection: GcovDetection&) -> bool {
    if detection.status != GcovStatus.Unprobed {
        return detection.status == GcovStatus.Ready;
    }
    var candidate: u8[>..] = [];
    var sibling = false;
    if gcov_sibling(compiler[..], candidate) {
        sibling = true;
        if gcov_matches(candidate[..], project, scratch, limits, detection) {
            return true;
        }
        if detection.status == GcovStatus.Cancelled {
            return false;
        }
    }
    var found: u8[>..] = [];
    var on_path = find_tool_in("gcov", search_path, found);
    if on_path && sibling && found[..] == candidate[..] {
        on_path = false;
    }
    if on_path && gcov_matches(found[..], project, scratch, limits, detection) {
        return true;
    }
    if detection.status == GcovStatus.Cancelled {
        return false;
    }
    if sibling || on_path {
        detection.status = GcovStatus.NotGnu;
    } else {
        detection.status = GcovStatus.Missing;
    }
    return false;
}

fn gcov_resolve(compiler: const u8[:], project: const u8[:], scratch: const u8[:],
    limits: process::Limits, detection: GcovDetection&) -> bool {
    var search_path: u8[>..] = [];
    if !env("PATH", search_path) {
        return gcov_resolve_in(compiler[..], "", project, scratch, limits, detection);
    }
    return gcov_resolve_in(compiler[..], search_path[..], project, scratch, limits, detection);
}
