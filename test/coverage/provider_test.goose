// Provider selection classifies real compiler banners and probes the toolchain once per run.
namespace coverage_provider_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.coverage.collector;
import src.coverage.model;
import src.coverage.provider;
import src.coverage.runner;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

fn limits() -> process::Limits {
    return process::Limits {
        deadline_ms: 5000,
        grace_ms: 100,
    };
}

fn executable(path: const u8[:], body: const u8[:]) {
    assert(write_file(path, body));
    assert(filesystem_support::chmod(path, 493) == 0);
}

fn fake_compiler(scratch: const u8[:], name: const u8[:], banner: const u8[:],
    counter: const u8[:]) -> u8[>..] {
    let path = str(scratch, "/", name);
    var body: u8[>..] = [];
    body.append("#!/bin/sh\n");
    if counter.len > 0 {
        body.append(str("printf 'version\\n' >> \"", counter, "\"\n"));
    }
    body.append(str("printf '", banner, "\\n'\n"));
    executable(path[..], body[..]);
    return path;
}

fn fake_goose(scratch: const u8[:], compiler: const u8[:], counter: const u8[:]) -> u8[>..] {
    let path = str(scratch, "/fake-goose");
    var body: u8[>..] = [];
    body.append("#!/bin/sh\n");
    if counter.len > 0 {
        body.append(str("printf 'toolchain\\n' >> \"", counter, "\"\n"));
    }
    body.append("printf 'C compiler:   gcc 17.0.0, found on PATH\\n              ");
    body.append(compiler);
    body.append("\\n'\n");
    executable(path[..], body[..]);
    return path;
}

fn test_clang_detection(outer: goosetest::Test&) {
    var upstream: u8[>..] = [];
    upstream.append("clang version 18.1.3 (https://github.com/llvm/llvm-project)\n");
    upstream.append("Target: aarch64-unknown-linux-gnu\n");
    assert(coverage::classify_version(upstream[..]) == coverage::Backend.Llvm);
    var apple: u8[>..] = [];
    apple.append("Apple clang version 17.0.0 (clang-1700.0.13.5)\n");
    apple.append("InstalledDir: /Library/Developer/CommandLineTools/usr/bin\n");
    assert(coverage::classify_version(apple[..]) == coverage::Backend.Llvm);
    let selected = coverage::select(coverage::Backend.Llvm);
    assert(selected.env_name == "llvm");
    assert(selected.accuracy == coverage::Accuracy.Exact);
    assert(selected.capabilities.instruments);
    assert(selected.capabilities.profiles);
    assert(selected.capabilities.exports_json);
    assert(coverage::collection_error(coverage::Backend.Llvm) == "");

    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let compiler = fake_compiler(scratch[..], "fake-clang",
        "Apple clang version 17.0.0 (clang-1700.0.13.5)", "");
    let goose = fake_goose(scratch[..], compiler[..], "");
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.Ready);
    assert(detection.backend == coverage::Backend.Llvm);
    assert(detection.compiler[..] == compiler[..]);
}

fn test_apple_gcc_alias(outer: goosetest::Test&) {
    var label: u8[>..] = [];
    assert(coverage::toolchain_compiler(
        "C compiler:   gcc 17.0.0, found on PATH\n              /usr/bin/gcc\n", label));
    assert(label == "/usr/bin/gcc");
    var apple: u8[>..] = [];
    apple.append("Apple clang version 17.0.0 (clang-1700.0.13.5)\n");
    apple.append("Target: arm64-apple-darwin25.6.0\n");
    apple.append("Thread model: posix\n");
    assert(coverage::classify_version(apple[..]) == coverage::Backend.Llvm);

    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let compiler = fake_compiler(scratch[..], "gcc",
        "Apple clang version 17.0.0 (clang-1700.0.13.5)", "");
    let goose = fake_goose(scratch[..], compiler[..], "");
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.Ready);
    assert(detection.backend == coverage::Backend.Llvm);
    assert(detection.compiler[..] == compiler[..]);
}

fn test_gnu_gcc_detection(outer: goosetest::Test&) {
    var ubuntu: u8[>..] = [];
    ubuntu.append("gcc (Ubuntu 13.2.0-23ubuntu4) 13.2.0\n");
    ubuntu.append("Copyright (C) 2023 Free Software Foundation, Inc.\n");
    assert(coverage::classify_version(ubuntu[..]) == coverage::Backend.Gcov);
    var homebrew: u8[>..] = [];
    homebrew.append("gcc-16 (Homebrew GCC 16.2.0) 16.2.0\n");
    homebrew.append("Copyright (C) 2026 Free Software Foundation, Inc.\n");
    assert(coverage::classify_version(homebrew[..]) == coverage::Backend.Gcov);
    var generic: u8[>..] = [];
    generic.append("cc (GCC) 12.2.0\n");
    assert(coverage::classify_version(generic[..]) == coverage::Backend.Gcov);
    let selected = coverage::select(coverage::Backend.Gcov);
    assert(selected.env_name == "gcov");
    assert(selected.accuracy == coverage::Accuracy.Exact);
    assert(selected.capabilities.instruments);
    assert(selected.capabilities.profiles);
    assert(selected.capabilities.exports_json);
    assert(coverage::select(coverage::Backend.Gcov, "optimized").accuracy
        == coverage::Accuracy.Approximate);
    assert(coverage::collection_error(coverage::Backend.Gcov)
        == "gcov collection is not implemented");

    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let compiler = fake_compiler(scratch[..], "gcc-16",
        "gcc-16 (Homebrew GCC 16.2.0) 16.2.0\\nCopyright (C) 2026 Free Software Foundation, Inc.",
        "");
    let goose = fake_goose(scratch[..], compiler[..], "");
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.Ready);
    assert(detection.backend == coverage::Backend.Gcov);
    assert(detection.compiler[..] == compiler[..]);
}

fn test_unsupported(outer: goosetest::Test&) {
    var empty: u8[>..] = [];
    assert(coverage::classify_version(empty[..]) == coverage::Backend.Unknown);
    assert(coverage::classify_version("cc: error: unknown option\n")
        == coverage::Backend.Unknown);
    assert(coverage::classify_version(
        "Microsoft (R) C/C++ Optimizing Compiler Version 19.00.24215\n")
        == coverage::Backend.Unknown);
    assert(coverage::classify_version("tcc version 0.9.27 (x86_64 Linux)\n")
        == coverage::Backend.Unknown);
    let selected = coverage::select(coverage::Backend.Unknown);
    assert(selected.backend == coverage::Backend.Unknown);
    assert(selected.env_name == "");
    assert(!selected.capabilities.instruments);
    assert(!selected.capabilities.profiles);
    assert(!selected.capabilities.exports_json);
    assert(coverage::failure_text(coverage::ProbeStatus.MissingCompiler)
        == "cannot determine the C compiler");
    assert(coverage::failure_text(coverage::ProbeStatus.VersionFailed)
        == "cannot determine the C compiler version");
    assert(coverage::failure_text(coverage::ProbeStatus.Unsupported)
        == "unsupported C compiler");
    assert(coverage::failure_text(coverage::ProbeStatus.Ready) == "");
    assert(coverage::failure_text(coverage::ProbeStatus.Unprobed) == "");

    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    var body: u8[>..] = [];
    body.append("#!/bin/sh\n");
    body.append("printf 'proprietary compiler 1.0\\n'\n");
    let compiler = str(scratch, "/vendor-cc");
    executable(compiler[..], body[..]);
    let goose = fake_goose(scratch[..], compiler[..], "");
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.Unsupported);
    assert(detection.backend == coverage::Backend.Unknown);
    assert(detection.compiler[..] == compiler[..]);
}

fn test_toolchain_variants(outer: goosetest::Test&) {
    var same_line: u8[>..] = [];
    assert(coverage::toolchain_compiler("C compiler: /usr/bin/clang\n", same_line));
    assert(same_line == "/usr/bin/clang");
    var crlf: u8[>..] = [];
    assert(coverage::toolchain_compiler(
        "C compiler:   gcc 16.2.0, found GOOSE_CC\r\n\t/opt/homebrew/bin/gcc-16\r\n", crlf));
    assert(crlf == "/opt/homebrew/bin/gcc-16");
    var unindented: u8[>..] = [];
    assert(coverage::toolchain_compiler("C compiler: gcc 13.2.0\n/tmp/toolchain/cc\n", unindented));
    assert(unindented == "/tmp/toolchain/cc");
    var spaced: u8[>..] = [];
    assert(coverage::toolchain_compiler(
        "C compiler:   Vendor C 1.0, found --compiler\n              /tmp/tool dir/vendor cc\n",
        spaced));
    assert(spaced == "/tmp/tool dir/vendor cc");
    var missing: u8[>..] = [];
    assert(!coverage::toolchain_compiler("C++ compiler: /usr/bin/clang++\n", missing));
    assert(missing.len == 0);
    assert(!coverage::toolchain_compiler("C compiler:   clang 17.0.0, found on PATH\n", missing));
    assert(missing.len == 0);
    assert(!coverage::toolchain_compiler("", missing));
    assert(missing.len == 0);
}

fn test_probe_failures(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let no_scratch = coverage::detect("goose", project[..], "", limits());
    assert(no_scratch.status == coverage::ProbeStatus.MissingCompiler);
    assert(no_scratch.backend == coverage::Backend.Unknown);
    assert(no_scratch.compiler.len == 0);
    var body: u8[>..] = [];
    body.append("#!/bin/sh\n");
    body.append("exit 3\n");
    let failing = str(scratch, "/failing-cc");
    executable(failing[..], body[..]);
    let goose = fake_goose(scratch[..], failing[..], "");
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.VersionFailed);
    assert(detection.backend == coverage::Backend.Unknown);
    assert(detection.compiler[..] == failing[..]);
}

fn test_spaced_compiler(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let directory = str(scratch, "/tool dir");
    assert(make_dir(directory[..]));
    let vendor = str(directory[..], "/vendor cc");
    executable(vendor[..], "#!/bin/sh\nprintf 'Vendor C 1.0\\n'\n");
    let goose = fake_goose(scratch[..], vendor[..], "");
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.Unsupported);
    assert(detection.backend == coverage::Backend.Unknown);
    assert(detection.compiler[..] == vendor[..]);
    assert(detection.compiler[..] != "/usr/bin/clang");
}

fn test_bounded_capture(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let compiler = fake_compiler(scratch[..], "clang",
        "Apple clang version 17.0.0 (clang-1700.0.13.5)", "");
    let goose = str(scratch, "/verbose-goose");
    var body: u8[>..] = [];
    body.append("#!/bin/sh\n");
    body.append(str("printf 'C compiler:   clang 17.0.0, found on PATH\\n              ",
        compiler, "\\n'\n"));
    body.append("i=0\n");
    body.append("while [ $i -lt 256 ]; do printf '%01024d' 0; i=$((i+1)); done\n");
    executable(goose[..], body[..]);
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.Ready);
    assert(detection.backend == coverage::Backend.Llvm);
    assert(detection.compiler[..] == compiler[..]);
}

fn test_probe_deadline(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let goose = str(scratch, "/hanging-goose");
    executable(goose[..], "#!/bin/sh\nsleep 30\n");
    let started = time_ns();
    let detection = coverage::detect(goose[..], project[..], project[..],
        process::Limits {
            deadline_ms: 300,
            grace_ms: 100,
        });
    let elapsed = (time_ns() - started) / 1000000;
    assert(detection.status == coverage::ProbeStatus.MissingCompiler);
    assert(elapsed < 5000);
}

fn test_probe_cancellation(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let goose = str(scratch, "/cancelling-goose");
    executable(goose[..], "#!/bin/sh\nkill -INT $PPID\nsleep 30\n");
    let detection = coverage::detect(goose[..], project[..], project[..], limits());
    assert(detection.status == coverage::ProbeStatus.Cancelled);
    assert(detection.cancel_signal == 2);
    assert(coverage::failure_text(coverage::ProbeStatus.Cancelled)
        == "coverage probe was cancelled");
}

fn test_detection_probed_once(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let path = filesystem_support::project(scratch, "p");
    let counter = str(scratch, "/probes.txt");
    assert(write_file(counter, ""));
    let compiler = fake_compiler(scratch[..], "gcc-16",
        "gcc-16 (Homebrew GCC 16.2.0) 16.2.0", counter[..]);
    let gcov = str(scratch, "/gcov-16");
    executable(gcov[..], str("#!/bin/sh\nprintf 'gcov-version\\n' >> \"", counter,
        "\"\nprintf 'gcov (Homebrew GCC 16.2.0) 16.2.0\\n'\n"));
    let goose = fake_goose(scratch[..], compiler[..], counter[..]);
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            project: path[..],
            profile: "debug",
        }, arena, hits, files, targets);
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    project.append(path[..]);
    options.compiler.append(goose[..]);
    let first = coverage::prepare(collector, options, "first", "first/tests", "first/tests");
    assert(first.ready);
    assert(first.backend == coverage::Backend.Gcov);
    assert(first.compiler[..] == compiler[..]);
    let second = coverage::prepare(collector, options, "second", "second/tests", "second/tests");
    assert(second.ready);
    assert(second.backend == coverage::Backend.Gcov);
    assert(second.compiler[..] == compiler[..]);
    var probes: u8[>..] = [];
    assert(read_file(counter, probes));
    assert(probes == "toolchain\nversion\ngcov-version\n");
    assert(!file_exists(str(path,
        "/goosetest_generated/coverage/second/debug/toolchain.txt")));
    assert(!file_exists(str(path,
        "/goosetest_generated/coverage/second/debug/compiler-version.txt")));
}

fn test_disabled_prepare_skips_probe(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let path = filesystem_support::project(scratch, "p");
    let counter = str(scratch, "/probes.txt");
    assert(write_file(counter, ""));
    let compiler = fake_compiler(scratch[..], "clang", "Apple clang version 17.0.0", counter[..]);
    let goose = fake_goose(scratch[..], compiler[..], counter[..]);
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: false,
            project: path[..],
        }, arena, hits, files, targets);
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    project.append(path[..]);
    options.compiler.append(goose[..]);
    let plan = coverage::prepare(collector, options, "default", "tests", "tests");
    assert(!plan.ready);
    var probes: u8[>..] = [];
    assert(read_file(counter, probes));
    assert(probes.len == 0);
}

fn unsupported_completion(project: const u8[:], strict: bool) -> i32 {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            project: project,
            output: "coverage/goose.json",
            strict: strict,
        }, arena, hits, files, targets);
    let unsupported = coverage::TargetPlan {
        selection: true,
        backend: coverage::Backend.Unknown,
        error: "unsupported C compiler",
    };
    coverage::fail_plan(collector, unsupported, "default", coverage::TargetStatus.Failed,
        "unsupported C compiler");
    let completion = coverage::finish(collector, 0);
    assert(completion.written);
    assert(completion.covered == 0);
    assert(completion.functions == 0);
    var report: u8[>..] = [];
    assert(read_file(str(project, "/coverage/goose.json"), report));
    assert(find(report[..], "\"backend\":\"unknown\"") >= 0);
    assert(find(report[..], "\"status\":\"failed\"") >= 0);
    assert(find(report[..], "\"incomplete\":true") >= 0);
    assert(find(report[..], "\"error\":\"unsupported C compiler\"") >= 0);
    return completion.status;
}

fn test_unsupported_status_policy(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let lenient_project = filesystem_support::project(scratch, "lenient");
    assert(unsupported_completion(lenient_project[..], false) == 0);
    let strict_project = filesystem_support::project(scratch, "strict");
    assert(unsupported_completion(strict_project[..], true) == 2);
}
