// LLVM provider builds bounded child environments, merges profiles, exports JSON, and maps symbols.
namespace coverage;

import os;

import src.coverage.llvm_parse;
import src.coverage.mapping;
import src.coverage.model;
import src.coverage.source_index;
import src.platform.process;

struct Tools {
    profdata: const u8[:] = "llvm-profdata",
    cov: const u8[:] = "llvm-cov",
}
struct BuildConfig {
    real_compiler: const u8[:] = "",
    shim: const u8[:] = "",
    log: const u8[:] = "",
}
enum ProviderError {
    None,
    InvalidInput,
    MissingTool,
    NoProfiles,
    Merge,
    Export,
    Parse,
    Mapping,
    ProfileLimit,
}

fn error_text(value: ProviderError) -> const u8[:] {
    match value {
        None => {
            return "";
        },
        InvalidInput => {
            return "invalid provider input";
        },
        MissingTool => {
            return "llvm-profdata or llvm-cov is unavailable";
        },
        NoProfiles => {
            return "no profile data was written";
        },
        Merge => {
            return "llvm-profdata merge failed";
        },
        Export => {
            return "llvm-cov export failed";
        },
        Parse => {
            return "llvm coverage export could not be parsed";
        },
        Mapping => {
            return "coverage symbol mapping failed";
        },
        ProfileLimit => {
            return "coverage profile count exceeds the limit";
        },
    }
}

fn append_entry(storage: u8[>..]&, starts: i64[>..]&, lengths: i64[>..]&, name: const u8[:],
    value: const u8[:]) -> bool {
    if name.len == 0 || name.len + value.len + 2 > 65536 - storage.len {
        return false;
    }
    let start = storage.len;
    storage.append(name);
    storage.push('=');
    storage.append(value);
    starts.push(start);
    lengths.push(storage.len - start);
    return true;
}

fn append_build_environment(entries: const u8[:][>..]&, storage: u8[>..]&,
    config: BuildConfig) -> bool {
    if config.real_compiler.len == 0 || config.shim.len == 0 || config.log.len == 0 {
        return false;
    }
    var starts: i64[>..] = [];
    var lengths: i64[>..] = [];
    if !append_entry(storage, starts, lengths, "GOOSETEST_COVERAGE_CC", "1") {
        return false;
    }
    if !append_entry(storage, starts, lengths, "GOOSETEST_COVERAGE_PROVIDER", "llvm") {
        return false;
    }
    if !append_entry(storage, starts, lengths, "GOOSETEST_COVERAGE_REAL_CC", config.real_compiler) {
        return false;
    }
    if !append_entry(storage, starts, lengths, "GOOSETEST_COVERAGE_SHIM", config.shim) {
        return false;
    }
    if !append_entry(storage, starts, lengths, "GOOSETEST_COVERAGE_LOG", config.log) {
        return false;
    }
    for index in 0..starts.len {
        entries.push(storage[starts[index]..starts[index] + lengths[index]]);
    }
    return true;
}

fn append_test_environment(entries: const u8[:][>..]&, storage: u8[>..]&,
    profile_dir: const u8[:]) -> bool {
    if profile_dir.len == 0 {
        return false;
    }
    let start = storage.len;
    storage.append("LLVM_PROFILE_FILE=");
    storage.append(profile_dir);
    storage.append("/%p.profraw");
    entries.push(storage[start..]);
    return true;
}

fn profile_suffix(name: const u8[:], suffix: const u8[:]) -> bool {
    if name.len < suffix.len {
        return false;
    }
    return name[name.len - suffix.len..] == suffix;
}

fn clean_profiles(directory: const u8[:]) -> bool {
    if directory.len == 0 {
        return false;
    }
    var listing: u8[>..] = [];
    if !list_dir(directory, listing) {
        return false;
    }
    var start = 0;
    for index in 0..listing.len + 1 {
        if index < listing.len && listing[index] != '\n' {
            continue;
        }
        let name = listing[start..index];
        start = index + 1;
        if !profile_suffix(name, ".profraw") && !profile_suffix(name, ".profdata") {
            continue;
        }
        let path = str(directory, "/", name);
        if file_exists(path) && !delete_file(path) {
            return false;
        }
    }
    return true;
}

fn collect_profiles(directory: const u8[:], storage: u8[>..]&, files: const u8[:][>..]&) -> i64 {
    var listing: u8[>..] = [];
    if !list_dir(directory, listing) {
        return -1;
    }
    var starts: i64[>..] = [];
    var lengths: i64[>..] = [];
    var start = 0;
    for index in 0..listing.len + 1 {
        if index < listing.len && listing[index] != '\n' {
            continue;
        }
        let name = listing[start..index];
        start = index + 1;
        if !profile_suffix(name, ".profraw") {
            continue;
        }
        if starts.len >= 256 {
            return -2;
        }
        starts.push(storage.len);
        storage.append(directory);
        storage.push('/');
        storage.append(name);
        lengths.push(storage.len - starts[starts.len - 1]);
    }
    for index in 0..starts.len {
        files.push(storage[starts[index]..starts[index] + lengths[index]]);
    }
    return 0;
}

fn merge_profiles(tools: Tools, directory: const u8[:], output: const u8[:],
    limits: process::Limits) -> ProviderError {
    if directory.len == 0 || output.len == 0 {
        return ProviderError.InvalidInput;
    }
    var storage: u8[>..] = [];
    var files: const u8[:][>..] = [];
    let collected = collect_profiles(directory, storage, files);
    if collected == -2 {
        return ProviderError.ProfileLimit;
    }
    if collected < 0 {
        return ProviderError.Merge;
    }
    if files.len == 0 {
        return ProviderError.NoProfiles;
    }
    var argv: const u8[:][>..] = [tools.profdata, "merge", "-sparse"];
    for file in files {
        if argv.len >= 240 {
            return ProviderError.ProfileLimit;
        }
        argv.push(file);
    }
    argv.push("-o");
    argv.push(output);
    let result = process::run(argv, ".", limits);
    if result.outcome == process::Outcome.LaunchFailed {
        return ProviderError.MissingTool;
    }
    if result.outcome != process::Outcome.Exited || result.exit_code != 0 {
        return ProviderError.Merge;
    }
    return ProviderError.None;
}

fn export_coverage(tools: Tools, binary: const u8[:], profdata: const u8[:], output: const u8[:],
    limits: process::Limits) -> ProviderError {
    if binary.len == 0 || profdata.len == 0 || output.len == 0 {
        return ProviderError.InvalidInput;
    }
    let profile = str("-instr-profile=", profdata);
    let argv: const u8[:][6] = [tools.cov, "export", binary, profile, "--skip-branches",
        "--skip-expansions"];
    let result = process::run_to_file(argv, ".", output, limits);
    if result.outcome == process::Outcome.LaunchFailed {
        return ProviderError.MissingTool;
    }
    if result.outcome != process::Outcome.Exited || result.exit_code != 0 {
        return ProviderError.Export;
    }
    return ProviderError.None;
}

fn parse_result(path: const u8[:], buffers: ParseBuffers&) -> ProviderError {
    let parsed = parse_export(path, buffers);
    if parsed.error == ParseError.None {
        return ProviderError.None;
    }
    return ProviderError.Parse;
}

fn map_result(parsed: ParseResult, index: SourceIndexBuffers&,
    buffers: MappingBuffers&) -> MappingResult {
    return map(parsed.symbols, index, buffers);
}

fn path_has_slash(path: const u8[:]) -> bool {
    for value in path {
        if value == '/' {
            return true;
        }
    }
    return false;
}

fn find_tool(name: const u8[:], output: u8[>..]&) -> bool {
    if name.len == 0 {
        return false;
    }
    if path_has_slash(name) {
        if !file_exists(name) {
            return false;
        }
        output.append(name);
        return true;
    }
    var path: u8[>..] = [];
    if !env("PATH", path) || path.len == 0 {
        return false;
    }
    var start = 0;
    for index in 0..path.len + 1 {
        if index == path.len || path[index] == ':' {
            let directory = path[start..index];
            var candidate: u8[>..] = [];
            if directory.len == 0 {
                candidate = str(name);
            } else {
                candidate = str(directory, "/", name);
            }
            if file_exists(candidate) {
                output.append(candidate);
                return true;
            }
            start = index + 1;
        }
    }
    return false;
}

fn trim_end(value: u8[>..]&) {
    while value.len > 0 && (value[value.len - 1] == '\n' || value[value.len - 1] == '\r'
        || value[value.len - 1] == ' ') {
        value.pop();
    }
}

fn xcrun_tool(name: const u8[:], scratch: const u8[:], limits: process::Limits,
    output: u8[>..]&) -> bool {
    var xcrun: u8[>..] = [];
    if !find_tool("xcrun", xcrun) {
        return false;
    }
    var directory: u8[>..] = [];
    if scratch.len == 0 {
        directory.append(".");
    } else {
        directory.append(scratch);
    }
    let capture = str(directory, "/xcrun-", name);
    let argv: const u8[:][3] = [xcrun, "-f", name];
    let result = process::run_to_file(argv, ".", capture, limits);
    if result.outcome != process::Outcome.Exited || result.exit_code != 0 {
        return false;
    }
    var text: u8[>..] = [];
    if !read_file(capture, text) {
        return false;
    }
    delete_file(capture);
    trim_end(text);
    if text.len == 0 || text[0] != '/' || !file_exists(text) {
        return false;
    }
    output.append(text);
    return true;
}

fn detect_tools(scratch: const u8[:], limits: process::Limits, storage: u8[>..]&, tools: Tools&,
    missing: u8[>..]&) -> bool {
    let profdata_start = storage.len;
    if !find_tool("llvm-profdata", storage) && !xcrun_tool("llvm-profdata", scratch, limits, storage) {
        missing.append("llvm-profdata");
        return false;
    }
    let profdata_end = storage.len;
    let cov_start = storage.len;
    if !find_tool("llvm-cov", storage) && !xcrun_tool("llvm-cov", scratch, limits, storage) {
        missing.append("llvm-cov");
        return false;
    }
    let cov_end = storage.len;
    tools.profdata = storage[profdata_start..profdata_end];
    tools.cov = storage[cov_start..cov_end];
    return true;
}

fn line_end(text: const u8[:], start: i64) -> i64 {
    var index = start;
    while index < text.len && text[index] != '\n' && text[index] != '\r' {
        index += 1;
    }
    return index;
}

fn toolchain_compiler(text: const u8[:], output: u8[>..]&) -> bool {
    let marker = "C compiler:";
    var at = 0;
    while at + marker.len <= text.len {
        if text[at..at + marker.len] == marker {
            var start = line_end(text, at) + 1;
            if start >= text.len {
                return false;
            }
            while start < text.len && (text[start] == ' ' || text[start] == '\t') {
                start += 1;
            }
            let finish = line_end(text, start);
            if finish <= start || text[start] != '/' {
                return false;
            }
            let path = text[start..finish];
            if !file_exists(path) {
                return false;
            }
            output.append(path);
            return true;
        }
        at += 1;
    }
    return false;
}

fn detect_compiler(goose_path: const u8[:], project: const u8[:], child_capture: const u8[:],
    tool_capture: const u8[:], limits: process::Limits, output: u8[>..]&) -> bool {
    if goose_path.len > 0 && project.len > 0 {
        let argv: const u8[:][2] = [goose_path, "toolchain"];
        let result = process::run_to_file(argv, project, child_capture, limits);
        var text: u8[>..] = [];
        if result.outcome == process::Outcome.Exited && result.exit_code == 0
            && read_file(tool_capture, text) {
            delete_file(tool_capture);
            if toolchain_compiler(text, output) {
                return true;
            }
        }
    }
    return find_tool("clang", output) || find_tool("cc", output);
}
