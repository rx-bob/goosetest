// CLI dispatch rejects invalid options before help or any project access.
namespace cli_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.cli;
import test_support.filesystem;
import test_support.selfhost;

fn test_invalid_options_before_help(outer: goosetest::Test&) {
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    options.help = true;
    options.error = "unit test invalid options";
    assert(cli::run(options) == 2);
    assert(project.len == 0);
}

fn test_help_without_project(outer: goosetest::Test&) {
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    options.help = true;
    assert(cli::run(options) == 0);
    assert(project.len == 0);
}

// ---- End-to-end ephemeral pipeline ---------------------------------------------------

let ENTRY: const u8[:] = ".goosetest_runner.goose";
let SIDECAR: const u8[:] = ".goosetest_runner.build";

fn passing_source() -> u8[>..] {
    var source: u8[>..] = [];
    source.append("namespace a_test;\n\nimport goosetest;\n\n");
    source.append("fn test_ok(t: goosetest::Test&) {\n    t.assert_true(true);\n}\n");
    return source;
}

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

// A zero-root fixture declares one runtime package directory and one test root; no authored
// entry, no root facade and no generated tree.
fn fixture(outer: goosetest::Test&, name: const u8[:], tests: const u8[:],
    source: const u8[:]) -> u8[>..] {
    let scratch = selfhost::scratch(outer);
    let root = str(scratch, "/", name);
    assert(make_dir(root));
    assert(make_dir(str(root, "/runtime")));
    assert(make_dir(str(root, "/test")));
    let test_root = str(root, "/", tests);
    assert(make_dir(test_root));
    assert(write_file(str(root, "/runtime/goosetest.goose"), "namespace goosetest;\n"));
    assert(write_file(str(test_root, "/a_test.goose"), source));
    return root;
}

fn configure(root: const u8[:], body: const u8[:]) {
    assert(write_file(str(root, "/goosetest.json"), body));
}

// The runner writes its completion record beside the cached binary, exactly like the
// generated runner does, so the CLI verifies an out-of-tree record.
fn runner_script(root: const u8[:], status: i32) -> u8[>..] {
    let path = str(root, "/fake-runner-", status);
    var source: u8[>..] = [];
    source.append("#!/usr/bin/env ruby\n");
    source.append("record = File.join(File.dirname(__FILE__), 'completion')\n");
    source.append(str("File.write(record, \"", status, "\\n\")\n"));
    source.append(str("exit ", status, "\n"));
    script(path, source);
    return path;
}

fn compiler_script(root: const u8[:], project: const u8[:], log: const u8[:],
    runner: const u8[:]) -> u8[>..] {
    let path = str(root, "/fake-goose");
    var source: u8[>..] = [];
    source.append("#!/usr/bin/env ruby\n");
    source.append("require 'fileutils'\n");
    source.append(str("entry = '", project, "/", ENTRY, "'\n"));
    source.append(str("sidecar = '", project, "/", SIDECAR, "'\n"));
    source.append(str("File.open('", log, "', 'a') do |file|\n"));
    source.append("  file.puts('build runner=' + (File.exist?(entry) ? 'present' : 'absent'))\n");
    source.append("  file.puts('build build=' + (File.exist?(sidecar) ? 'present' : 'absent'))\n");
    source.append("end\n");
    source.append("dest = ARGV[ARGV.index('-o') + 1]\n");
    source.append(str("FileUtils.cp('", runner, "', dest)\n"));
    source.append("File.chmod(0o755, dest)\n");
    source.append("exit 0\n");
    script(path, source);
    return path;
}

fn failing_compiler(root: const u8[:], log: const u8[:]) -> u8[>..] {
    let path = str(root, "/fake-goose-fail");
    var source: u8[>..] = [];
    source.append("#!/usr/bin/env ruby\n");
    source.append(str("File.open('", log, "', 'a') { |file| file.puts('build failed') }\n"));
    source.append("exit 1\n");
    script(path, source);
    return path;
}

fn run_test(project: const u8[:], compiler: const u8[:], keep_generated: bool) -> i32 {
    var project_buf: u8[>..] = [];
    var options = arguments::new_options(project_buf);
    options.project.append(project[..]);
    options.compiler.append(compiler[..]);
    options.command = arguments::Command.Test;
    options.no_coverage = true;
    options.keep_generated = keep_generated;
    return cli::run(options);
}

fn clean_project(project: const u8[:]) -> bool {
    if file_exists(str(project, "/", ENTRY)) {
        return false;
    }
    if file_exists(str(project, "/", SIDECAR)) {
        return false;
    }
    return !file_exists(str(project, "/.goosetest_runner.tmp"));
}

fn configured(project: const u8[:], build: const u8[:]) {
    var body: u8[>..] = [];
    body.append("{\"version\":1,\"targets\":[{\"name\":\"core\",\"packages\":{\"goosetest\":\"runtime\"},");
    body.append("\"tests\":[{\"path\":\"test\",\"kind\":\"unit\"}]");
    if build.len > 0 {
        body.append(str(",\"build\":\"", build, "\""));
    }
    body.append("}]}");
    configure(project, body[..]);
}

fn test_passing_run_leaves_no_generated_state(outer: goosetest::Test&) {
    let root = fixture(outer, "passing", "test", passing_source()[..]);
    let log = str(root, "/calls.log");
    let runner = runner_script(root[..], 0);
    let compiler = compiler_script(root[..], root[..], log[..], runner[..]);
    configured(root[..], "");
    assert(run_test(root[..], compiler[..], false) == 0);
    assert(clean_project(root[..]));
    var calls: u8[>..] = [];
    assert(read_file(log[..], calls));
    assert(has_line(calls[..], "build runner=present"));
}

fn test_assertion_failure_status_and_clean_repo(outer: goosetest::Test&) {
    let root = fixture(outer, "assertion", "test", passing_source()[..]);
    let log = str(root, "/calls.log");
    let runner = runner_script(root[..], 1);
    let compiler = compiler_script(root[..], root[..], log[..], runner[..]);
    configured(root[..], "");
    assert(run_test(root[..], compiler[..], false) == 1);
    assert(clean_project(root[..]));
}

fn test_compile_failure_status_and_clean_repo(outer: goosetest::Test&) {
    let root = fixture(outer, "compile", "test", passing_source()[..]);
    let log = str(root, "/calls.log");
    let compiler = failing_compiler(root[..], log[..]);
    configured(root[..], "");
    assert(run_test(root[..], compiler[..], false) == 2);
    assert(clean_project(root[..]));
}

fn test_keep_generated_retains_runner(outer: goosetest::Test&) {
    let root = fixture(outer, "keep", "test", passing_source()[..]);
    let log = str(root, "/calls.log");
    let compiler = failing_compiler(root[..], log[..]);
    configured(root[..], "");
    assert(run_test(root[..], compiler[..], true) == 2);
    assert(file_exists(str(root, "/", ENTRY)));
}

fn test_preflight_failure_leaves_no_ephemeral_files(outer: goosetest::Test&) {
    let root = fixture(outer, "preflight", "test", passing_source()[..]);
    let log = str(root, "/calls.log");
    let runner = runner_script(root[..], 0);
    let compiler = compiler_script(root[..], root[..], log[..], runner[..]);
    configured(root[..], "missing.build");
    assert(run_test(root[..], compiler[..], false) == 2);
    assert(clean_project(root[..]));
    assert(!file_exists(log[..]));
}

// A pure-Goose target after a native target never links the previous sidecar.
fn test_multi_target_sidecar_isolation(outer: goosetest::Test&) {
    let root = fixture(outer, "isolation", "test/alpha", passing_source()[..]);
    let beta = str(root, "/test/beta");
    assert(make_dir(beta[..]));
    assert(write_file(str(beta, "/a_test.goose"), passing_source()[..]));
    assert(write_file(str(root, "/alpha.build"), "c_sources = [];\n"));
    let log = str(root, "/calls.log");
    let runner = runner_script(root[..], 0);
    let compiler = compiler_script(root[..], root[..], log[..], runner[..]);
    var body: u8[>..] = [];
    body.append("{\"version\":1,\"targets\":[");
    body.append("{\"name\":\"alpha\",\"packages\":{\"goosetest\":\"runtime\"},");
    body.append("\"tests\":[{\"path\":\"test/alpha\",\"kind\":\"unit\"}],\"build\":\"alpha.build\"},");
    body.append("{\"name\":\"beta\",\"packages\":{\"goosetest\":\"runtime\"},");
    body.append("\"tests\":[{\"path\":\"test/beta\",\"kind\":\"unit\"}]}]}");
    configure(root[..], body[..]);
    assert(run_test(root[..], compiler[..], false) == 0);
    var calls: u8[>..] = [];
    assert(read_file(log[..], calls));
    assert(count_line(calls[..], "build build=present") == 1);
    assert(count_line(calls[..], "build build=absent") == 1);
    assert(clean_project(root[..]));
}
