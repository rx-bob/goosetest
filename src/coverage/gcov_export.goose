// Gcov JSON export: bounded .gcda/.gcno pairing, one gcov process per pair, streaming parse.
namespace coverage;

import os;
import std;

import src.coverage.gcov;
import src.coverage.gcov_parse;
import src.coverage.model;
import src.platform.coverage_io;
import src.platform.process;

struct GcovExportLimits {
    max_pairs: i64 = 256,
    max_warnings: i64 = 64,
    max_pair_bytes: i64 = 4194304,
    max_cache_dirs: i64 = 256,
    max_cache_files: i64 = 4096,
    max_cache_depth: i64 = 8,
    max_object_files: i64 = 4096,
    max_path_bytes: i64 = 1048576,
}
struct GcovExportInput {
    tool: u8[..4096] = [],
    pairs_dir: u8[..4096] = [],
    cache_root: u8[..4096] = [],
    object_root: u8[..4096] = [],
    export_limits: GcovExportLimits = GcovExportLimits {
        ..
    },
}
enum GcovExportError {
    None,
    NoObjects,
    ScanLimit,
    ReadFailure,
    PairLimit,
    CopyFailure,
    MissingTool,
    Export,
    Cancelled,
    Parse,
    Format,
    JsonLimit,
    SymbolLimit,
    NameLimit,
}

fn gcov_export_text(error: GcovExportError) -> const u8[:] {
    match error {
        None => {
            return "";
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
    }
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
            return GcovExportError.NameLimit;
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

fn gcov_copy_bounded(source: const u8[:], destination: const u8[:], limit: i64) -> bool {
    if source.len == 0 || destination.len == 0 || limit <= 0 {
        return false;
    }
    var bytes: u8[>..] = [];
    var offset: i64 = 0;
    while true {
        if bytes.len > limit {
            return false;
        }
        let budget = min(limit + 1 - bytes.len, 1048576);
        let count = coverage_io::read_chunk(source, offset, bytes, budget);
        if count < 0 {
            return false;
        }
        if count == 0 {
            break;
        }
        offset += count;
    }
    if bytes.len > limit {
        return false;
    }
    return write_file(destination, bytes[..]);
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

fn gcov_pair_copy(gcda: const u8[:], object: const u8[:], prefix: const u8[:],
    limit: i64) -> bool {
    let gcda_target = str(prefix, ".gcda");
    let gcno_target = str(prefix, ".gcno");
    return gcov_copy_bounded(gcda, gcda_target[..], limit)
        && gcov_copy_bounded(object, gcno_target[..], limit);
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
    if result.outcome != process::Outcome.Exited || result.exit_code != 0 {
        return GcovExportError.Export;
    }
    return GcovExportError.None;
}

fn gcov_export(input: GcovExportInput, profiles: const u8[:][:], limits: process::Limits,
    parse: GcovParseBuffers&, warnings: Warning[>..]&,
    warn_storage: u8[>..]&) -> GcovExportError {
    let export_limits = input.export_limits;
    if input.pairs_dir.len == 0 || input.pairs_dir.len > 4096 {
        return GcovExportError.CopyFailure;
    }
    if input.tool.len == 0 {
        return GcovExportError.MissingTool;
    }
    var cache_storage: u8[>..] = [];
    var cache_objects: const u8[:][>..] = [];
    let cache_error = gcov_objects(input.cache_root[..], ".gcno", cache_storage, cache_objects,
        export_limits);
    if cache_error != GcovExportError.None {
        return cache_error;
    }
    var object_storage: u8[>..] = [];
    var object_files: const u8[:][>..] = [];
    var object_limits = export_limits;
    object_limits.max_cache_dirs = 8;
    object_limits.max_cache_depth = 0;
    let object_error = gcov_objects(input.object_root[..], ".gcno", object_storage, object_files,
        object_limits);
    if object_error != GcovExportError.None {
        return object_error;
    }
    if cache_objects.len == 0 && object_files.len == 0 {
        return GcovExportError.NoObjects;
    }
    if !gcov_pairs_clean(input.pairs_dir[..], export_limits.max_pairs * 3 + 16) {
        return GcovExportError.CopyFailure;
    }
    if !make_dir(input.pairs_dir[..]) {
        return GcovExportError.CopyFailure;
    }
    var position: i64 = 0;
    var pairs: i64 = 0;
    while position < profiles.len {
        let gcda = profiles[position];
        position += 1;
        if pairs >= export_limits.max_pairs {
            return GcovExportError.PairLimit;
        }
        var object: u8[>..] = [];
        if !gcov_object_for(gcov_basename(gcda), cache_objects[..], object_files[..], object) {
            gcov_export_warn(warnings, warn_storage, export_limits, "gcov_object_missing",
                gcov_basename(gcda), "matching gcov object file is missing");
            continue;
        }
        let prefix = str(input.pairs_dir[..], "/", pairs);
        if !gcov_pair_copy(gcda, object[..], prefix[..], export_limits.max_pair_bytes) {
            return GcovExportError.CopyFailure;
        }
        let json_target = str(prefix, ".json");
        let ran = gcov_export_pair(input.tool[..], input.pairs_dir[..], pairs, json_target[..],
            limits);
        if ran != GcovExportError.None {
            return ran;
        }
        let parsed = parse_gcov(json_target[..], parse);
        if parsed.error != GcovParseError.None {
            return gcov_export_error_text(parsed.error);
        }
        delete_file(json_target[..]);
        pairs += 1;
    }
    if pairs == 0 {
        return GcovExportError.NoObjects;
    }
    return GcovExportError.None;
}
