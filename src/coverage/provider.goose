// Provider selection classifies one bounded, cancellable compiler probe per run; model.Backend.Unknown is Unsupported.
namespace coverage;

import os;

import src.coverage.model;
import src.platform.coverage_io;
import src.platform.process;

struct Capabilities {
    instruments: bool = false,
    profiles: bool = false,
    exports_json: bool = false,
}
struct Provider {
    backend: Backend = Backend.Unknown,
    env_name: const u8[:] = "",
    accuracy: Accuracy = Accuracy.Exact,
    capabilities: Capabilities = Capabilities {
        ..
    },
}
enum ProbeStatus {
    Unprobed,
    Ready,
    MissingCompiler,
    VersionFailed,
    Unsupported,
    Cancelled,
}
struct Detection {
    status: ProbeStatus = ProbeStatus.Unprobed,
    backend: Backend = Backend.Unknown,
    compiler: u8[..4096] = [],
    cancel_signal: i32 = 0,
}
enum ProbeOutcome {
    Completed,
    Missing,
    Cancelled,
}
struct ProbeRun {
    outcome: ProbeOutcome = ProbeOutcome.Missing,
    signal: i32 = 0,
}

fn accuracy_for(backend: Backend, profile: const u8[:]) -> Accuracy {
    if backend == Backend.Gcov && profile == "optimized" {
        return Accuracy.Approximate;
    }
    return Accuracy.Exact;
}

fn select(backend: Backend, profile: const u8[:] = "debug") -> Provider {
    match backend {
        Llvm => {
            return Provider {
                backend: Backend.Llvm,
                env_name: "llvm",
                accuracy: Accuracy.Exact,
                capabilities: Capabilities {
                    instruments: true,
                    profiles: true,
                    exports_json: true,
                },
            };
        },
        Gcov => {
            return Provider {
                backend: Backend.Gcov,
                env_name: "gcov",
                accuracy: accuracy_for(Backend.Gcov, profile),
                capabilities: Capabilities {
                    instruments: true,
                    profiles: true,
                    exports_json: true,
                },
            };
        },
        Unknown => {
            return Provider {
                ..
            };
        },
    }
}

fn failure_text(status: ProbeStatus) -> const u8[:] {
    match status {
        Unprobed => {
            return "";
        },
        Ready => {
            return "";
        },
        MissingCompiler => {
            return "cannot determine the C compiler";
        },
        VersionFailed => {
            return "cannot determine the C compiler version";
        },
        Unsupported => {
            return "unsupported C compiler";
        },
        Cancelled => {
            return "coverage probe was cancelled";
        },
    }
}

fn collection_error(backend: Backend) -> const u8[:] {
    match backend {
        Llvm => {
            return "";
        },
        Gcov => {
            return "gcov collection is not implemented";
        },
        Unknown => {
            return "coverage is unsupported for this compiler";
        },
    }
}

fn lower_byte(byte: u8) -> u8 {
    if byte >= 'A' && byte <= 'Z' {
        return byte + 32;
    }
    return byte;
}

fn contains_text(text: const u8[:], needle: const u8[:]) -> bool {
    if needle.len == 0 || text.len < needle.len {
        return false;
    }
    for start in 0..text.len - needle.len + 1 {
        var matched = true;
        for offset in 0..needle.len {
            if lower_byte(text[start + offset]) != lower_byte(needle[offset]) {
                matched = false;
                break;
            }
        }
        if matched {
            return true;
        }
    }
    return false;
}

fn classify_version(text: const u8[:]) -> Backend {
    if contains_text(text, "clang") {
        return Backend.Llvm;
    }
    if contains_text(text, "free software foundation") || contains_text(text, "gcc") {
        return Backend.Gcov;
    }
    return Backend.Unknown;
}

fn path_has_slash(path: const u8[:]) -> bool {
    for byte in path {
        if byte == '/' {
            return true;
        }
    }
    return false;
}

fn find_tool(name: const u8[:], output: u8[>..]&) -> bool {
    var path: u8[>..] = [];
    if !env("PATH", path) {
        return find_tool_in(name, "", output);
    }
    return find_tool_in(name, path[..], output);
}

fn find_tool_in(name: const u8[:], path: const u8[:], output: u8[>..]&) -> bool {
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
    if path.len == 0 {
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

fn capture_path(scratch: const u8[:], name: const u8[:]) -> u8[>..] {
    var path: u8[>..] = [];
    path.append(scratch);
    if path.len > 0 && path[path.len - 1] != '/' {
        path.push('/');
    }
    path.append(name);
    return path;
}

fn line_end(text: const u8[:], start: i64) -> i64 {
    var index = start;
    while index < text.len && text[index] != '\n' && text[index] != '\r' {
        index += 1;
    }
    return index;
}

fn next_line(text: const u8[:], start: i64) -> i64 {
    var index = line_end(text, start);
    while index < text.len && (text[index] == '\r' || text[index] == '\n') {
        index += 1;
    }
    return index;
}

fn space_byte(byte: u8) -> bool {
    return byte == ' ' || byte == '\t';
}

fn looks_like_path(value: const u8[:]) -> bool {
    if value.len == 0 || value.len > 4096 {
        return false;
    }
    var separator = false;
    for byte in value {
        if byte == '/' {
            separator = true;
            continue;
        }
        if byte <= ' ' {
            return false;
        }
    }
    return separator;
}

fn path_candidate(text: const u8[:], start: i64, output: u8[>..]&) -> bool {
    var at = start;
    while at < text.len && space_byte(text[at]) {
        at += 1;
    }
    var finish = line_end(text, at);
    while finish > at && space_byte(text[finish - 1]) {
        finish -= 1;
    }
    let value = text[at..finish];
    if !looks_like_path(value) {
        return false;
    }
    output.append(value);
    return true;
}

fn continuation_path(text: const u8[:], start: i64, output: u8[>..]&) -> bool {
    var at = start;
    while at < text.len && space_byte(text[at]) {
        at += 1;
    }
    var finish = line_end(text, at);
    while finish > at && space_byte(text[finish - 1]) {
        finish -= 1;
    }
    let value = text[at..finish];
    if value.len == 0 || value.len > 4096 || value[0] != '/' {
        return false;
    }
    output.append(value);
    return true;
}

fn toolchain_compiler(text: const u8[:], output: u8[>..]&) -> bool {
    let marker = "C compiler:";
    var at = 0;
    while at + marker.len <= text.len {
        if text[at..at + marker.len] != marker {
            at += 1;
            continue;
        }
        if path_candidate(text, at + marker.len, output) {
            return true;
        }
        let next = next_line(text, at);
        if next < text.len && continuation_path(text, next, output) {
            return true;
        }
        return false;
    }
    return false;
}

fn run_capture(argv: const u8[:][:], project: const u8[:], capture: const u8[:],
    limits: process::Limits, text: u8[>..]&, limit: i64) -> ProbeRun {
    var run = ProbeRun {
        ..
    };
    let result = process::run_to_file(argv, project, capture, limits);
    if result.outcome == process::Outcome.Cancelled {
        delete_file(capture);
        run.outcome = ProbeOutcome.Cancelled;
        run.signal = result.signal as i32;
        return run;
    }
    if result.outcome != process::Outcome.Exited || result.exit_code != 0 {
        delete_file(capture);
        return run;
    }
    let count = coverage_io::read_chunk(capture, 0, text, limit);
    delete_file(capture);
    if count <= 0 {
        return run;
    }
    run.outcome = ProbeOutcome.Completed;
    return run;
}

fn compiler_path(goose_path: const u8[:], project: const u8[:], scratch: const u8[:],
    limits: process::Limits, output: u8[>..]&) -> ProbeRun {
    var run = ProbeRun {
        ..
    };
    if goose_path.len == 0 || project.len == 0 {
        return run;
    }
    let capture = capture_path(scratch, "toolchain.txt");
    let argv: const u8[:][2] = [goose_path, "toolchain"];
    var text: u8[>..] = [];
    run = run_capture(argv, project, capture, limits, text, 65536);
    if run.outcome != ProbeOutcome.Completed {
        return run;
    }
    var candidate: u8[>..] = [];
    if !toolchain_compiler(text[..], candidate) || !file_exists(candidate[..]) {
        run.outcome = ProbeOutcome.Missing;
        return run;
    }
    output.append(candidate[..]);
    return run;
}

fn version_text(compiler: const u8[:], project: const u8[:], scratch: const u8[:],
    limits: process::Limits, output: u8[>..]&) -> ProbeRun {
    return tool_version(compiler, project, scratch, "compiler-version.txt", limits, output);
}

fn tool_version(tool: const u8[:], project: const u8[:], scratch: const u8[:],
    capture_name: const u8[:], limits: process::Limits, output: u8[>..]&) -> ProbeRun {
    let capture = capture_path(scratch, capture_name);
    let argv: const u8[:][2] = [tool, "--version"];
    return run_capture(argv, project, capture, limits, output, 4096);
}

fn detect(goose_path: const u8[:], project: const u8[:], scratch: const u8[:],
    limits: process::Limits) -> Detection {
    var detection = Detection {
        ..
    };
    if scratch.len == 0 {
        detection.status = ProbeStatus.MissingCompiler;
        return detection;
    }
    var compiler: u8[>..] = [];
    let first = compiler_path(goose_path, project, scratch, limits, compiler);
    if first.outcome == ProbeOutcome.Cancelled {
        detection.status = ProbeStatus.Cancelled;
        detection.cancel_signal = first.signal;
        return detection;
    }
    if first.outcome != ProbeOutcome.Completed {
        detection.status = ProbeStatus.MissingCompiler;
        return detection;
    }
    detection.compiler.append(compiler[..]);
    var version: u8[>..] = [];
    let second = version_text(compiler[..], project, scratch, limits, version);
    if second.outcome == ProbeOutcome.Cancelled {
        detection.status = ProbeStatus.Cancelled;
        detection.cancel_signal = second.signal;
        return detection;
    }
    if second.outcome != ProbeOutcome.Completed {
        detection.status = ProbeStatus.VersionFailed;
        return detection;
    }
    detection.backend = classify_version(version[..]);
    if detection.backend == Backend.Unknown {
        detection.status = ProbeStatus.Unsupported;
        return detection;
    }
    detection.status = ProbeStatus.Ready;
    return detection;
}
