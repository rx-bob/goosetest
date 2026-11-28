// Stage policy distinguishes assertion failures from incomplete process outcomes.
namespace command_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.coverage.collector;
import src.execution.command;
import src.execution.outcome;
import src.execution.pipeline;
import src.generation.model;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

let ENTRY: const u8[:] = ".goosetest_runner.goose";
let SIDECAR: const u8[:] = ".goosetest_runner.build";
let SENTINEL: const u8[:] = "// goosetest:ephemeral-v1\n";
let RUNNER_SOURCE: const u8[:] = "// goosetest:ephemeral-v1\nfn main() { exit(0); }\n";

fn test_normal_status(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        pid: 42,
        reaped: true,
        ..
    };
    assert(outcome::stage_status(result, false) == 0);
    assert(outcome::stage_status(result, true) == 0);
    result.exit_code = 1;
    assert(outcome::stage_status(result, false) == 2);
    assert(outcome::stage_status(result, true) == 1);
    for code in[2, 7, 127, 255] {
        result.exit_code = code;
        assert(outcome::stage_status(result, false) == 2);
        assert(outcome::stage_status(result, true) == 2);
    }
}

fn test_incomplete_outcomes(outer: goosetest::Test&) {
    for outcome in[process::Outcome.LaunchFailed, process::Outcome.Signaled, process::Outcome.Deadline,
        process::Outcome.SystemError, process::Outcome.InvalidInput] {
        let result = process::ProcessResult {
            outcome: outcome,
            exit_code: 0,
            ..
        };
        assert(outcome::stage_status(result, false) == 2);
        assert(outcome::stage_status(result, true) == 2);
    }
}

fn test_cleanup_errors(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        pid: 42,
        reaped: true,
        cleanup_error: 5,
        ..
    };
    assert(outcome::stage_status(result, true) == 2);
    result.cleanup_error = 0;
    result.reaped = false;
    assert(outcome::stage_status(result, true) == 2);
}

fn test_cancellation(outer: goosetest::Test&) {
    for signal in[2, 15] {
        let result = process::ProcessResult {
            outcome: process::Outcome.Cancelled,
            signal: signal,
            exit_code: 0,
            pid: 42,
            reaped: true,
            ..
        };
        assert(outcome::stage_status(result, false) == 128 + signal);
        assert(outcome::stage_status(result, true) == 128 + signal);
    }
}

fn test_continue_requires_cleanup_and_reaping(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        pid: 42,
        reaped: true,
        ..
    };
    assert(outcome::process_clean(result));
    result.cleanup_error = 5;
    assert(!outcome::process_clean(result));
    result.cleanup_error = 0;
    result.reaped = false;
    assert(!outcome::process_clean(result));
    result.outcome = process::Outcome.Cancelled;
    result.reaped = true;
    assert(!outcome::process_clean(result));
}

// The coverage run-end classification follows the final CLI status so a partial report
// never claims a complete run.
fn test_run_end_classification(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        pid: 42,
        reaped: true,
        ..
    };
    assert(outcome::run_end(result, 0) == coverage::RunEnd.Completed);
    assert(outcome::run_end(result, 1) == coverage::RunEnd.Completed);
    assert(outcome::run_end(result, 2) == coverage::RunEnd.Failed);
    result.outcome = process::Outcome.Deadline;
    assert(outcome::run_end(result, 2) == coverage::RunEnd.Deadline);
    result.outcome = process::Outcome.Cancelled;
    result.signal = 2;
    assert(outcome::run_end(result, 130) == coverage::RunEnd.Cancelled);
    result.outcome = process::Outcome.Exited;
    assert(outcome::run_end(result, 130) == coverage::RunEnd.Cancelled);
}

// ---- Ephemeral runner lifecycle -------------------------------------------------------

fn script(path: const u8[:], source: u8[>..]&) {
    assert(write_file(path, source[..]));
    assert(filesystem_support::chmod(path, 493) == 0);
}

fn has_line(text: const u8[:], expected: const u8[:]) -> bool {
    var start = 0;
    for index in 0..text.len + 1 {
        if index < text.len && text[index] != '\n' {
            continue;
        }
        let line = text[start..index];
        start = index + 1;
        if line == expected {
            return true;
        }
    }
    return false;
}

fn count_line(text: const u8[:], expected: const u8[:]) -> i64 {
    var count: i64 = 0;
    var start = 0;
    for index in 0..text.len + 1 {
        if index < text.len && text[index] != '\n' {
            continue;
        }
        let line = text[start..index];
        start = index + 1;
        if line == expected {
            count += 1;
        }
    }
    return count;
}

fn project(outer: goosetest::Test&, name: const u8[:]) -> u8[>..] {
    let scratch = selfhost::scratch(outer);
    let path = str(scratch, "/", name);
    assert(make_dir(path));
    let workspace = str(scratch, "/workspace");
    assert(make_dir(workspace));
    return path;
}

fn workspace(project_path: const u8[:]) -> u8[>..] {
    var path: u8[>..] = [];
    let index = project_path.len - 1;
    for offset in 0..project_path.len {
        if project_path[offset] == '/' {
            path.clear();
            path.append(project_path[0..offset]);
        }
    }
    path.append("/workspace");
    return path;
}

// The fake compiler logs the ephemeral state it sees, then installs the fake runner. The
// runner logs the same state at execution time and writes the cached completion record.
fn compile_tools(root: const u8[:], project_path: const u8[:], log: const u8[:],
    completion: const u8[:], status: i32) -> u8[>..] {
    let runner = str(root, "/fake-runner");
    var runner_source: u8[>..] = [];
    runner_source.append("#!/usr/bin/env ruby\n");
    runner_source.append(str("entry = '", project_path, "/", ENTRY, "'\n"));
    runner_source.append(str("sidecar = '", project_path, "/", SIDECAR, "'\n"));
    runner_source.append(str("File.open('", log, "', 'a') do |file|\n"));
    runner_source.append("  file.puts('run runner=' + (File.exist?(entry) ? 'present' : 'absent'))\n");
    runner_source.append("  file.puts('run build=' + (File.exist?(sidecar) ? 'present' : 'absent'))\n");
    runner_source.append("end\n");
    runner_source.append(str("File.write('", completion, "', \"", status, "\\n\")\n"));
    runner_source.append(str("exit ", status, "\n"));
    script(runner, runner_source);
    let compiler = str(root, "/fake-goose");
    var compiler_source: u8[>..] = [];
    compiler_source.append("#!/usr/bin/env ruby\n");
    compiler_source.append(str("entry = '", project_path, "/", ENTRY, "'\n"));
    compiler_source.append(str("sidecar = '", project_path, "/", SIDECAR, "'\n"));
    compiler_source.append(str("File.open('", log, "', 'a') do |file|\n"));
    compiler_source.append("  file.puts('build runner=' + (File.exist?(entry) ? 'present' : 'absent'))\n");
    compiler_source.append("  file.puts('build build=' + (File.exist?(sidecar) ? 'present' : 'absent'))\n");
    compiler_source.append("end\n");
    compiler_source.append("dest = ARGV[ARGV.index('-o') + 1]\n");
    compiler_source.append(str("File.open(dest, 'w') { |file| file.write(File.read('", runner, "')) }\n"));
    compiler_source.append("File.chmod(0o755, dest)\n");
    compiler_source.append("exit 0\n");
    script(compiler, compiler_source);
    return compiler;
}

fn failing_compiler(root: const u8[:], log: const u8[:]) -> u8[>..] {
    let compiler = str(root, "/fake-goose-fail");
    var source: u8[>..] = [];
    source.append("#!/usr/bin/env ruby\n");
    source.append(str("File.open('", log, "', 'a') { |file| file.puts('build failed') }\n"));
    source.append("exit 1\n");
    script(compiler, source);
    return compiler;
}

fn options_for(project_path: const u8[:], compiler: const u8[:],
    project_buf: u8[>..]&) -> arguments::Options {
    var options = arguments::new_options(project_buf);
    options.project.append(project_path[..]);
    options.compiler.append(compiler[..]);
    options.command = arguments::Command.Test;
    options.no_coverage = true;
    return options;
}

fn target_for(name: const u8[:], build: const u8[:], workspace_path: const u8[:]) -> command::Target {
    return command::Target {
        name: name,
        build: build,
        workspace: workspace_path,
    };
}

fn execution_for(target: command::Target, workspace_path: const u8[:],
    binary: const u8[:], completion: const u8[:]) -> command::Execution {
    return command::Execution {
        target: target,
        key: command::target_key(target),
        workspace: workspace_path,
        binary_path: binary,
        completion_path: completion,
    };
}

// Writes the ephemeral pair, then removes it: the sentinel-owned pair is the only project
// mutation the pipeline ever makes.
fn test_stage_and_unlink_pair(outer: goosetest::Test&) {
    let project_path = project(outer, "stage_pair");
    let workspace_path = workspace(project_path[..]);
    var project_buf: u8[>..] = [];
    var options = options_for(project_path[..], "goose", project_buf);
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    output.source.append(RUNNER_SOURCE);
    let target = target_for("", "", workspace_path[..]);
    assert(pipeline::stage_ephemeral(options, output, target, "") == 0);
    assert(file_exists(str(project_path, "/", ENTRY)));
    var build_source: u8[>..] = [];
    build_source.append("c_sources = [];\n");
    assert(pipeline::stage_ephemeral(options, output, target, build_source[..]) == 0);
    var sidecar: u8[>..] = [];
    assert(read_file(str(project_path, "/", SIDECAR), sidecar));
    assert(sidecar.len > SENTINEL.len);
    assert(sidecar[0..SENTINEL.len] == SENTINEL);
    // A pure-Goose target after a native one drops the previous sidecar.
    assert(pipeline::stage_ephemeral(options, output, target, "") == 0);
    assert(!file_exists(str(project_path, "/", SIDECAR)));
    assert(pipeline::unlink_ephemeral(options, target) == 0);
    assert(!file_exists(str(project_path, "/", ENTRY)));
    assert(!file_exists(str(project_path, "/", SIDECAR)));
}

// The build sees the ephemeral pair; execution must not. The completion record lives beside
// the cached binary and is verified from there.
fn test_build_unlinks_before_execution(outer: goosetest::Test&) {
    let project_path = project(outer, "ordering");
    let workspace_path = workspace(project_path[..]);
    let scratch = selfhost::scratch(outer);
    let log = str(scratch, "/ordering.log");
    let completion = str(project_path, "/completion");
    let compiler = compile_tools(scratch[..], project_path[..], log[..], completion[..], 0);
    var project_buf: u8[>..] = [];
    var options = options_for(project_path[..], compiler[..], project_buf);
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    output.source.append(RUNNER_SOURCE);
    let target = target_for("", "", workspace_path[..]);
    assert(pipeline::stage_ephemeral(options, output, target, "") == 0);
    var binary: u8[>..] = [];
    binary = str(project_path, "/tests");
    let result = build_into(options, execution_for(target, workspace_path[..], binary[..],
        completion[..]));
    assert(result.status == 0);
    var calls: u8[>..] = [];
    assert(read_file(log[..], calls));
    assert(has_line(calls[..], "build runner=present"));
    assert(has_line(calls[..], "run runner=absent"));
    assert(has_line(calls[..], "run build=absent"));
    assert(!file_exists(str(project_path, "/", ENTRY)));
    assert(file_exists(completion[..]));
}

// Coverage stays disabled here: this suite owns the build/unlink/execute contract only.
fn build_into(options: arguments::Options&, execution: command::Execution) -> command::Result {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
        }, arena, hits, files, targets);
    return pipeline::build_and_execute(options, execution, collector, coverage::TargetPlan {
            ..
        });
}

fn test_compile_failure_cleanup(outer: goosetest::Test&) {
    let project_path = project(outer, "compile_failure");
    let workspace_path = workspace(project_path[..]);
    let scratch = selfhost::scratch(outer);
    let log = str(scratch, "/failure.log");
    let compiler = failing_compiler(scratch[..], log[..]);
    var project_buf: u8[>..] = [];
    var options = options_for(project_path[..], compiler[..], project_buf);
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    output.source.append(RUNNER_SOURCE);
    let target = target_for("", "", workspace_path[..]);
    assert(pipeline::stage_ephemeral(options, output, target, "") == 0);
    var binary: u8[>..] = [];
    binary = str(project_path, "/tests");
    var completion: u8[>..] = [];
    completion = str(project_path, "/completion");
    let result = build_into(options, execution_for(target, workspace_path[..], binary[..],
        completion[..]));
    assert(result.status == 2);
    assert(!file_exists(str(project_path, "/", ENTRY)));
}

fn test_keep_generated_retains_pair(outer: goosetest::Test&) {
    let project_path = project(outer, "keep_generated");
    let workspace_path = workspace(project_path[..]);
    let scratch = selfhost::scratch(outer);
    let log = str(scratch, "/keep.log");
    let compiler = failing_compiler(scratch[..], log[..]);
    var project_buf: u8[>..] = [];
    var options = options_for(project_path[..], compiler[..], project_buf);
    options.keep_generated = true;
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    output.source.append(RUNNER_SOURCE);
    let target = target_for("", "", workspace_path[..]);
    assert(pipeline::stage_ephemeral(options, output, target, "") == 0);
    var binary: u8[>..] = [];
    binary = str(project_path, "/tests");
    var completion: u8[>..] = [];
    completion = str(project_path, "/completion");
    let result = build_into(options, execution_for(target, workspace_path[..], binary[..],
        completion[..]));
    assert(result.status == 2);
    assert(file_exists(str(project_path, "/", ENTRY)));
}

fn test_missing_completion_is_incomplete(outer: goosetest::Test&) {
    let project_path = project(outer, "missing_completion");
    let workspace_path = workspace(project_path[..]);
    let scratch = selfhost::scratch(outer);
    let log = str(scratch, "/completion.log");
    // The runner writes a sibling record, so the expected cache path stays missing.
    let written = str(project_path, "/runner-completion");
    let completion = str(project_path, "/absent-completion");
    let compiler = compile_tools(scratch[..], project_path[..], log[..], written[..], 0);
    var project_buf: u8[>..] = [];
    var options = options_for(project_path[..], compiler[..], project_buf);
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    output.source.append(RUNNER_SOURCE);
    let target = target_for("", "", workspace_path[..]);
    assert(pipeline::stage_ephemeral(options, output, target, "") == 0);
    var binary: u8[>..] = [];
    binary = str(project_path, "/tests");
    let result = build_into(options, execution_for(target, workspace_path[..], binary[..],
        completion[..]));
    assert(result.status == 2);
    assert(!file_exists(str(project_path, "/", ENTRY)));
}

// A native target's sidecar must never be visible to the next pure-Goose target.
fn test_build_sidecar_does_not_leak_between_targets(outer: goosetest::Test&) {
    let project_path = project(outer, "sidecar_isolation");
    let workspace_path = workspace(project_path[..]);
    let scratch = selfhost::scratch(outer);
    let log = str(scratch, "/isolation.log");
    let completion = str(project_path, "/completion");
    let compiler = compile_tools(scratch[..], project_path[..], log[..], completion[..], 0);
    var project_buf: u8[>..] = [];
    var options = options_for(project_path[..], compiler[..], project_buf);
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors);
    output.source.append(RUNNER_SOURCE);
    var binary: u8[>..] = [];
    binary = str(project_path, "/tests");
    var build_source: u8[>..] = [];
    build_source.append("c_sources = [];\n");
    let native = target_for("alpha", "", workspace_path[..]);
    assert(pipeline::stage_ephemeral(options, output, native, build_source[..]) == 0);
    let native_result = build_into(options, execution_for(native, workspace_path[..],
        binary[..], completion[..]));
    assert(native_result.status == 0);
    let goose_only = target_for("beta", "", workspace_path[..]);
    assert(pipeline::stage_ephemeral(options, output, goose_only, "") == 0);
    let goose_result = build_into(options, execution_for(goose_only, workspace_path[..],
        binary[..], completion[..]));
    assert(goose_result.status == 0);
    var calls: u8[>..] = [];
    assert(read_file(log[..], calls));
    assert(count_line(calls[..], "build build=present") == 1);
    assert(count_line(calls[..], "build build=absent") == 1);
}
