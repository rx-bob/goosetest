// Tool doubles and temporary projects for the coverage performance suite.
namespace coverage_performance_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.coverage.collector;
import src.coverage.llvm_parse;
import src.coverage.model;
import src.coverage.source_index;
import src.coverage.source_index_io;
import src.discovery.model;
import src.execution.command;
import src.execution.pipeline;
import src.platform.filesystem;
import src.platform.staging;
import test_support.filesystem;
import test_support.selfhost;

fn count_lines(content: const u8[:], prefix: const u8[:], exact: bool) -> i64 {
    var count: i64 = 0;
    var start = 0;
    for index in 0..content.len + 1 {
        if index < content.len && content[index] != '\n' {
            continue;
        }
        let line = content[start..index];
        start = index + 1;
        if exact {
            if line == prefix {
                count += 1;
            }
        } else if line.len >= prefix.len && line[0..prefix.len] == prefix {
            count += 1;
        }
    }
    return count;
}

fn count_text(content: const u8[:], needle: const u8[:]) -> i64 {
    if needle.len == 0 {
        return 0;
    }
    var count: i64 = 0;
    var at = 0;
    while at + needle.len <= content.len {
        if content[at..at + needle.len] == needle {
            count += 1;
        }
        at += 1;
    }
    return count;
}

fn script(path: const u8[:], content: u8[>..]&) {
    assert(write_file(path, content[..]));
    assert(filesystem_support::chmod(path, 493) == 0);
}

// Fake goose/compiler, runner, and provider tools append one line per invocation to the
// shared log. The runner also writes the completion record so the pipeline sees a clean
// status; no test-only hook exists in production code.
fn prepare_tools(root: const u8[:]) -> u8[>..] {
    let log = str(root, "/calls.log");
    let runner = str(root, "/fake-runner");
    var runner_source: u8[>..] = [];
    runner_source.append("#!/usr/bin/env ruby\n");
    runner_source.append(str("File.open('", log, "', 'a') { |file| file.puts('run') }\n"));
    runner_source.append("File.binwrite('completion', \"0\\n\")\n");
    runner_source.append("exit 0\n");
    script(runner, runner_source);
    var compiler_source: u8[>..] = [];
    compiler_source.append("#!/usr/bin/env ruby\n");
    compiler_source.append(str("log = '", log, "'\n"));
    compiler_source.append(str("runner = '", runner, "'\n"));
    compiler_source.append("File.open(log, 'a') do |file|\n");
    compiler_source.append("  file.puts('build ' + ARGV.join(' '))\n");
    compiler_source.append("  file.puts('coverage_cc=' + ENV['GOOSETEST_COVERAGE_CC'].to_s)\n");
    compiler_source.append("end\n");
    compiler_source.append("if ARGV.include?('-o')\n");
    compiler_source.append("  dest = ARGV[ARGV.index('-o') + 1]\n");
    compiler_source.append("  File.open(dest, 'w') { |file| file.write(File.read(runner)) }\n");
    compiler_source.append("  File.chmod(0o755, dest)\n");
    compiler_source.append("end\n");
    compiler_source.append("exit 0\n");
    script(str(root, "/fake-goose"), compiler_source);
    var profdata_source: u8[>..] = [];
    profdata_source.append("#!/usr/bin/env ruby\n");
    profdata_source.append(str("File.open('", log, "', 'a') { |file| file.puts('profdata ' + ARGV.join(' ')) }\n"));
    profdata_source.append("File.write(ARGV[ARGV.index('-o') + 1], 'merged')\n");
    profdata_source.append("exit 0\n");
    script(str(root, "/fake-profdata"), profdata_source);
    var cov_source: u8[>..] = [];
    cov_source.append("#!/usr/bin/env ruby\n");
    cov_source.append(str("File.open('", log, "', 'a') { |file| file.puts('cov ' + ARGV.join(' ')) }\n"));
    cov_source.append("puts('{\"data\":[{\"functions\":[{\"name\":\"main_g\",\"count\":1}]}]}')\n");
    cov_source.append("exit 0\n");
    script(str(root, "/fake-cov"), cov_source);
    var gcov_source: u8[>..] = [];
    gcov_source.append("#!/usr/bin/env ruby\n");
    gcov_source.append(str("File.open('", log, "', 'a') { |file| file.puts('gcov ' + ARGV.join(' ')) }\n"));
    gcov_source.append("exit 2\n");
    script(str(root, "/fake-gcov"), gcov_source);
    return log;
}

fn prepare_project(project: const u8[:]) {
    assert(make_dir(str(project, "/goosetest_generated")));
    assert(write_file(str(project, "/goosetest_root.goose"), "fn main() -> i64 { return 0; }\n"));
}

// The fake build "produced" the generated C inside the compiler home it was given: the plain
// cache home is goosetest_generated/cache/<target>/debug-coverage, and collect reads
// <compiler_home>/build/prog/<module>/, so a real file keeps the pipeline on its success path.
fn prepare_generated(project: const u8[:]) {
    var workspace: u8[>..] = [];
    let fd = staging::workspace(project, "", workspace);
    assert(fd >= 0);
    assert(filesystem::close_project(fd) == 0);
    assert(staging::prepare_dirs(workspace[..], "default", "debug", true) == 0);
    let home = str(workspace, "/goose_home/default/debug-coverage");
    assert(make_dir(str(home, "/build")));
    assert(make_dir(str(home, "/build/prog")));
    assert(make_dir(str(home, "/build/prog/goosetest_root")));
    assert(write_file(str(home, "/build/prog/goosetest_root/goosetest_root.c"),
        "int main(void) { return 0; }\n"));
}

fn prepare_coverage(project: const u8[:]) {
    assert(make_dir(str(project, "/goosetest_generated/coverage")));
    assert(make_dir(str(project, "/goosetest_generated/coverage/default")));
    assert(make_dir(str(project, "/goosetest_generated/coverage/default/debug")));
    assert(make_dir(str(project, "/goosetest_generated/coverage/default/debug/profiles")));
    assert(write_file(str(project,
        "/goosetest_generated/coverage/default/debug/profiles/run.profraw"), "raw"));
}

// A prepared plan mirrors what coverage::prepare produces, but points the tools at the
// fake binaries so the real pipeline runs without llvm-profdata or llvm-cov.
fn ready_plan(project: const u8[:], root: const u8[:]) -> coverage::TargetPlan {
    var plan = coverage::TargetPlan {
        ready: true,
        target: "",
        entry: "goosetest_root.goose",
        backend: coverage::Backend.Llvm,
    };
    plan.compiler.append("/usr/bin/clang");
    plan.wrapper.append(str(root, "/fake-wrapper"));
    plan.child_root.append("goosetest_generated/coverage/default/debug");
    plan.tool_root.append(project);
    plan.tool_root.append("/goosetest_generated/coverage/default/debug");
    plan.tool_binary.append(project);
    plan.tool_binary.append("/goosetest_generated/tests");
    plan.profdata_tool.append(str(root, "/fake-profdata"));
    plan.cov_tool.append(str(root, "/fake-cov"));
    return plan;
}

struct PipelineOutcome {
    status: i32 = 0,
    continue_allowed: bool = true,
    targets: i64 = 0,
    hits: i64 = 0,
    failed: bool = false,
    target_status: coverage::TargetStatus = coverage::TargetStatus.NotRun,
    target_error: u8[..256] = [],
    target_compiler: u8[..256] = [],
    target_backend: coverage::Backend = coverage::Backend.Unknown,
}

fn pipeline(project: const u8[:], root: const u8[:], enabled: bool) -> PipelineOutcome {
    var project_buf: u8[>..] = [];
    var options = arguments::new_options(project_buf);
    options.project.append(project[..]);
    options.compiler.append(str(root, "/fake-goose"));
    var workspace: u8[>..] = [];
    let fd = staging::workspace(project[..], "", workspace);
    assert(fd >= 0);
    assert(filesystem::close_project(fd) == 0);
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: enabled,
            project: project[..],
            output: "coverage/goose.json",
            profile: "debug",
        }, arena, hits, files, targets);
    var binary: u8[>..] = [];
    binary = str(project[..], "/tests");
    var completion: u8[>..] = [];
    completion = str(project[..], "/completion");
    let result = pipeline::build_and_execute(options, command::Execution {
            target: command::Target {
                name: "",
                build: "",
                workspace: workspace[..],
            },
            key: "default",
            workspace: workspace[..],
            binary_path: binary[..],
            completion_path: completion[..],
        }, collector, ready_plan(project[..], root));
    var outcome = PipelineOutcome {
        status: result.status,
        continue_allowed: result.continue_allowed,
        targets: collector.targets.len,
        hits: collector.hits.len,
        failed: collector.failure,
    };
    if collector.targets.len > 0 {
        let record = collector.targets[0];
        outcome.target_status = record.status;
        outcome.target_error.append(coverage::span_text(collector, record.error));
        outcome.target_compiler.append(coverage::span_text(collector, record.compiler));
        outcome.target_backend = record.backend;
    }
    return outcome;
}

fn scenario(outer: goosetest::Test&, name: const u8[:]) -> u8[>..] {
    let scratch = selfhost::scratch(outer);
    let root = str(scratch, "/", name);
    assert(make_dir(root));
    assert(make_dir(str(root, "/project")));
    return root;
}
