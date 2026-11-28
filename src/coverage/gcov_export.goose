// Gcov JSON export: 64 MiB pair cap for real multi-megabyte objects, one gcov process per pair.
namespace coverage;

import os;
import std;

import src.coverage.gcov;
import src.coverage.gcov_parse;
import src.coverage.mapping;
import src.platform.coverage_io;
import src.platform.process;

struct GcovExportLimits {
    max_pairs: i64 = 256,
    max_warnings: i64 = 64,
    max_pair_bytes: i64 = 67108864,
    max_cache_dirs: i64 = 256,
    max_cache_files: i64 = 4096,
    max_cache_depth: i64 = 8,
    max_object_files: i64 = 4096,
    max_path_bytes: i64 = 1048576,
    max_export_ms: i64 = 600000,
}
struct GcovExportInput {
    tool: u8[..4096] = [],
    pairs_dir: u8[..4096] = [],
    cache_root: u8[..4096] = [],
    object_root: u8[..4096] = [],
    source: u8[..4096] = [],
    export_limits: GcovExportLimits = GcovExportLimits {
        ..
    },
}
struct GcovExportResult {
    error: GcovExportError = GcovExportError.None,
    message: u8[..1024] = [],
}
struct GcovPairCopy {
    error: GcovExportError = GcovExportError.None,
    path: u8[..4096] = [],
    bytes: i64 = 0,
}
struct GcovPairRequest {
    tool: u8[..4096] = [],
    directory: u8[..4096] = [],
    expected: u8[..4096] = [],
    index: i64 = 0,
    limits: process::Limits = process::Limits {
        ..
    },
}
enum GcovExportError {
    None,
    InvalidLimits,
    NoObjects,
    ScanLimit,
    ReadFailure,
    PairLimit,
    PairSize,
    PairClean,
    PairDir,
    CopyFailure,
    MissingTool,
    Export,
    Cancelled,
    Deadline,
    Parse,
    Format,
    JsonLimit,
    SymbolLimit,
    NameLimit,
    StorageLimit,
}

fn gcov_export_text(error: GcovExportError) -> const u8[:] {
    match error {
        None => {
            return "";
        },
        InvalidLimits => {
            return "gcov export limits are invalid";
        },
        NoObjects => {
            return "gcov object files are missing for the collected profiles";
        },
        ScanLimit => {
            return "gcov object file scan exceeds the limit";
        },
        ReadFailure => {
            return "gcov profile data is unreadable";
        },
        PairLimit => {
            return "gcov profile count exceeds the export limit";
        },
        PairSize => {
            return "gcov profile pairing exceeds the byte limit";
        },
        PairClean => {
            return "gcov profile pairing directory could not be cleaned";
        },
        PairDir => {
            return "gcov profile pairing directory could not be created";
        },
        CopyFailure => {
            return "gcov profile pairing failed";
        },
        MissingTool => {
            return "gcov could not be executed";
        },
        Export => {
            return "gcov export failed";
        },
        Cancelled => {
            return "gcov export was cancelled";
        },
        Deadline => {
            return "gcov export exceeded the time limit";
        },
        Parse => {
            return "gcov JSON export could not be parsed";
        },
        Format => {
            return "gcov JSON format is unsupported";
        },
        JsonLimit => {
            return "gcov JSON export exceeds the byte limit";
        },
        SymbolLimit => {
            return "gcov function count exceeds the limit";
        },
        NameLimit => {
            return "gcov function name exceeds the byte limit";
        },
        StorageLimit => {
            return "gcov function name storage exceeds the byte limit";
        },
    }
}

fn gcov_export_failure(error: GcovExportError, detail: const u8[:]) -> GcovExportResult {
    var result = GcovExportResult {
        error: error
    };
    let room = if detail.len > 1024 {
        1024
    } else {
        detail.len
    };
    result.message.append(detail[0..room]);
    return result;
}

fn gcov_export_limits_valid(limits: GcovExportLimits) -> bool {
    return limits.max_pairs > 0 && limits.max_warnings >= 0 && limits.max_pair_bytes > 0
        && limits.max_cache_dirs >= 0 && limits.max_cache_files > 0
        && limits.max_cache_depth >= 0 && limits.max_object_files > 0
        && limits.max_path_bytes > 0 && limits.max_export_ms > 0
        && limits.max_export_ms <= 86400000;
}

fn gcov_basename(path: const u8[:]) -> const u8[:] {
    var start: i64 = 0;
    for index in 0..path.len {
        if path[index] == '/' {
            start = index + 1;
        }
    }
    return path[start..];
}

fn gcov_stem(path: const u8[:]) -> const u8[:] {
    let base = gcov_basename(path);
    if base.len <= 5 {
        return base;
    }
    return base[0..base.len - 5];
}

fn gcov_export_error_text(error: GcovParseError) -> GcovExportError {
    match error {
        None => {
            return GcovExportError.None;
        },
        InvalidLimits => {
            return GcovExportError.ReadFailure;
        },
        Open => {
            return GcovExportError.ReadFailure;
        },
        SymbolLimit => {
            return GcovExportError.SymbolLimit;
        },
        FileLimit => {
            return GcovExportError.Parse;
        },
        NameLimit => {
            return GcovExportError.NameLimit;
        },
        StorageLimit => {
            return GcovExportError.StorageLimit;
        },
        Malformed => {
            return GcovExportError.Parse;
        },
        Format => {
            return GcovExportError.Format;
        },
        JsonLimit => {
            return GcovExportError.JsonLimit;
        },
    }
}

fn gcov_export_warn(warnings: Warning[>..]&, storage: u8[>..]&, limits: GcovExportLimits,
    code: const u8[:], target: const u8[:], message: const u8[:]) {
    if warnings.len >= limits.max_warnings || storage.len + target.len > 65536 {
        return;
    }
    let start = storage.len;
    storage.append(target);
    warnings.push(Warning {
            code: code,
            target: storage[start..],
            message: message,
        });
}

enum GcovCopyStatus {
    None,
    Size,
    Failure,
}

fn gcov_copy_bounded(source: const u8[:], destination: const u8[:], limit: i64,
    copied: i64&) -> GcovCopyStatus {
    copied = 0;
    if source.len == 0 || destination.len == 0 || limit <= 0 {
        return GcovCopyStatus.Failure;
    }
    if file_exists(destination[..]) && !delete_file(destination[..]) {
        return GcovCopyStatus.Failure;
    }
    var chunk: u8[>..] = [];
    while true {
        if copied > limit {
            return GcovCopyStatus.Size;
        }
        chunk.clear();
        let budget = min(limit + 1 - copied, 1048576);
        let count = coverage_io::read_chunk(source, copied, chunk, budget);
        if count < 0 {
            return GcovCopyStatus.Failure;
        }
        if count == 0 {
            return GcovCopyStatus.None;
        }
        if !append_file(destination[..], chunk[..]) {
            return GcovCopyStatus.Failure;
        }
        copied += count;
    }
    return GcovCopyStatus.Failure;
}

fn gcov_objects(root: const u8[:], suffix: const u8[:], storage: u8[>..]&,
    files: const u8[:][>..]&, limits: GcovExportLimits) -> GcovExportError {
    if root.len == 0 {
        return GcovExportError.None;
    }
    let scanned = gcov_scan_matching(root, suffix, storage, files, GcovScanLimits {
            max_files: limits.max_cache_files,
            max_dirs: limits.max_cache_dirs,
            max_depth: limits.max_cache_depth,
            max_bytes: limits.max_path_bytes,
        });
    if scanned == GcovScanError.MissingDirectory {
        return GcovExportError.None;
    }
    if scanned == GcovScanError.ReadFailure {
        return GcovExportError.ReadFailure;
    }
    if scanned != GcovScanError.None {
        return GcovExportError.ScanLimit;
    }
    return GcovExportError.None;
}

fn gcov_object_for(base: const u8[:], cache_files: const u8[:][:],
    object_files: const u8[:][:], output: u8[>..]&) -> bool {
    let stem = gcov_stem(base);
    for path in cache_files {
        if gcov_stem(path) == stem {
            output.append(path);
            return true;
        }
    }
    for path in object_files {
        if gcov_stem(path) == stem {
            output.append(path);
            return true;
        }
    }
    return false;
}

fn gcov_export_objects(input: GcovExportInput, limits: GcovExportLimits,
    cache_storage: u8[>..]&, object_storage: u8[>..]&,
    cache_objects: const u8[:][>..]&, object_files: const u8[:][>..]&) -> GcovExportError {
    let cache_error = gcov_objects(input.cache_root[..], ".gcno", cache_storage, cache_objects,
        limits);
    if cache_error != GcovExportError.None {
        return cache_error;
    }
    var object_limits = limits;
    object_limits.max_cache_dirs = 8;
    // Program objects sit beside the binary at <workspace>/<target>/, one level down.
    object_limits.max_cache_depth = 1;
    object_limits.max_cache_files = limits.max_object_files;
    let object_error = gcov_objects(input.object_root[..], ".gcno", object_storage, object_files,
        object_limits);
    if object_error != GcovExportError.None {
        return object_error;
    }
    if cache_objects.len == 0 && object_files.len == 0 {
        return GcovExportError.NoObjects;
    }
    return GcovExportError.None;
}

fn gcov_pair_copy(gcda: const u8[:], object: const u8[:], prefix: const u8[:],
    limit: i64) -> GcovPairCopy {
    let gcda_target = str(prefix, ".gcda");
    let gcno_target = str(prefix, ".gcno");
    var copied: i64 = 0;
    let first = gcov_copy_bounded(gcda, gcda_target[..], limit, copied);
    if first != GcovCopyStatus.None {
        var result = GcovPairCopy {
            bytes: copied
        };
        result.path.append(gcda);
        if first == GcovCopyStatus.Size {
            result.error = GcovExportError.PairSize;
        } else {
            result.error = GcovExportError.CopyFailure;
        }
        return result;
    }
    let second = gcov_copy_bounded(object, gcno_target[..], limit, copied);
    var result = GcovPairCopy {
        bytes: copied
    };
    if second == GcovCopyStatus.None {
        return result;
    }
    result.path.append(object);
    if second == GcovCopyStatus.Size {
        result.error = GcovExportError.PairSize;
    } else {
        result.error = GcovExportError.CopyFailure;
    }
    return result;
}

fn gcov_pair_failure(copy: GcovPairCopy, limit: i64) -> GcovExportResult {
    if copy.error == GcovExportError.PairSize {
        return gcov_export_failure(copy.error, str(gcov_basename(copy.path[..]), ": read ",
            copy.bytes, " bytes, limit ", limit));
    }
    return gcov_export_failure(copy.error, str(gcov_basename(copy.path[..]),
        ": unreadable after ", copy.bytes, " bytes"));
}

fn gcov_export_pair(tool: const u8[:], directory: const u8[:], index: i64,
    output: const u8[:], limits: process::Limits) -> GcovExportError {
    let object = str(index, ".gcno");
    let argv: const u8[:][4] = [tool, "-j", "-t", object];
    let result = process::run_to_file(argv, directory, output, limits);
    if result.outcome == process::Outcome.LaunchFailed {
        return GcovExportError.MissingTool;
    }
    if result.outcome == process::Outcome.Cancelled {
        return GcovExportError.Cancelled;
    }
    if result.outcome == process::Outcome.Deadline {
        return GcovExportError.Deadline;
    }
    if result.outcome != process::Outcome.Exited || result.exit_code != 0 {
        return GcovExportError.Export;
    }
    return GcovExportError.None;
}

fn gcov_pair_limits(limits: process::Limits, deadline: i64) -> process::Limits {
    var remaining = (deadline - clock_ns()) / 1000000;
    if remaining < 1 {
        remaining = 1;
    }
    var pair = process::Limits {
        deadline_ms: limits.deadline_ms,
        grace_ms: limits.grace_ms,
    };
    if remaining < pair.deadline_ms {
        pair.deadline_ms = remaining;
    }
    return pair;
}

fn gcov_export_parsed(request: GcovPairRequest,
    parse: GcovParseBuffers&) -> GcovExportError {
    let json_target = str(request.directory[..], "/", request.index, ".json");
    let ran = gcov_export_pair(request.tool[..], request.directory[..], request.index,
        json_target[..], request.limits);
    var parsed = GcovParseError.None;
    if ran == GcovExportError.None {
        parsed = parse_gcov(json_target[..], request.expected[..], parse).error;
    }
    delete_file(json_target[..]);
    if ran != GcovExportError.None {
        return ran;
    }
    return gcov_export_error_text(parsed);
}

fn gcov_object(gcda: const u8[:], cache_objects: const u8[:][:], object_files: const u8[:][:],
    warnings: Warning[>..]&, warn_storage: u8[>..]&, limits: GcovExportLimits,
    object: u8[>..]&) -> bool {
    if gcov_object_for(gcov_basename(gcda), cache_objects, object_files, object) {
        return true;
    }
    gcov_export_warn(warnings, warn_storage, limits, "gcov_object_missing",
        gcov_basename(gcda), "matching gcov object file is missing");
    return false;
}

fn gcov_export(input: GcovExportInput, profiles: const u8[:][:], limits: process::Limits,
    parse: GcovParseBuffers&, warnings: Warning[>..]&,
    warn_storage: u8[>..]&) -> GcovExportResult {
    let export_limits = input.export_limits;
    if !gcov_export_limits_valid(export_limits) {
        return gcov_export_failure(GcovExportError.InvalidLimits, "");
    }
    if input.pairs_dir.len == 0 || input.pairs_dir.len > 4096 {
        return gcov_export_failure(GcovExportError.PairDir, gcov_basename(input.pairs_dir[..]));
    }
    if input.tool.len == 0 {
        return gcov_export_failure(GcovExportError.MissingTool, "");
    }
    var cache_storage: u8[>..] = [];
    var object_storage: u8[>..] = [];
    var cache_objects: const u8[:][>..] = [];
    var object_files: const u8[:][>..] = [];
    let object_error = gcov_export_objects(input, export_limits, cache_storage, object_storage,
        cache_objects, object_files);
    if object_error != GcovExportError.None {
        return gcov_export_failure(object_error, "");
    }
    if !gcov_pairs_clean(input.pairs_dir[..], export_limits.max_pairs * 3 + 16) {
        return gcov_export_failure(GcovExportError.PairClean, gcov_basename(input.pairs_dir[..]));
    }
    if !make_dir(input.pairs_dir[..]) {
        return gcov_export_failure(GcovExportError.PairDir, gcov_basename(input.pairs_dir[..]));
    }
    let deadline = clock_ns() + export_limits.max_export_ms * 1000000;
    var position: i64 = 0;
    var pairs: i64 = 0;
    while position < profiles.len {
        let gcda = profiles[position];
        position += 1;
        if pairs >= export_limits.max_pairs {
            return gcov_export_failure(GcovExportError.PairLimit, "");
        }
        var object: u8[>..] = [];
        if !gcov_object(gcda, cache_objects[..], object_files[..], warnings, warn_storage,
            export_limits, object) {
            continue;
        }
        let prefix = str(input.pairs_dir[..], "/", pairs);
        let copy = gcov_pair_copy(gcda, object[..], prefix[..], export_limits.max_pair_bytes);
        if copy.error != GcovExportError.None {
            return gcov_pair_failure(copy, export_limits.max_pair_bytes);
        }
        if clock_ns() >= deadline {
            return gcov_export_failure(GcovExportError.Deadline, "");
        }
        let request = GcovPairRequest {
            tool: input.tool,
            directory: input.pairs_dir,
            expected: input.source,
            index: pairs,
            limits: gcov_pair_limits(limits, deadline),
        };
        let ran = gcov_export_parsed(request, parse);
        if ran != GcovExportError.None {
            return gcov_export_failure(ran, "");
        }
        pairs += 1;
    }
    if pairs == 0 {
        return gcov_export_failure(GcovExportError.NoObjects, "");
    }
    return GcovExportResult {
        ..
    };
}
