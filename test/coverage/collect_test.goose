// Collect maps generated C entries, provider status, and artifacts to stable per-target records.
namespace coverage_collect_test;

import os;
import std;

import goosetest;
import src.coverage.collect;
import src.coverage.collector;
import src.coverage.compiled_files;
import src.coverage.llvm_parse;
import src.coverage.mapping;
import src.coverage.model;
import src.coverage.source_index;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

fn with_collector<F>(project: const u8[:]) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            project: project,
            profile: "debug",
        }, arena, hits, files, targets);
    F(collector);
}

fn prepared_plan(collector: coverage::Collector&, target: const u8[:],
    workspace: const u8[:]) -> coverage::TargetPlan {
    var plan = coverage::TargetPlan {
        target: target,
        ready: true,
        backend: coverage::Backend.Llvm,
    };
    coverage::fill_paths(collector, plan, workspace, "tests");
    plan.compiler.append("/usr/bin/clang");
    return plan;
}

fn test_generated_name(outer: goosetest::Test&) {
    var name: u8[>..] = [];
    assert(coverage::generated_name("src/sample.goose", name));
    assert(name == "sample.c");
}

fn test_generated_name_rejects_empty_stem(outer: goosetest::Test&) {
    var name: u8[>..] = [];
    assert(!coverage::generated_name(".goose", name));
    assert(name.len == 0);
}

fn test_has_suffix(outer: goosetest::Test&) {
    assert(coverage::has_suffix("sample.c", ".c"));
    assert(!coverage::has_suffix("sample.goose", ".c"));
}

fn test_run_end_status(outer: goosetest::Test&) {
    assert(coverage::run_end_error(coverage::RunEnd.Completed) == "");
    assert(coverage::run_end_error(coverage::RunEnd.Failed)
        == "target ended before the run completed");
    assert(coverage::run_end_error(coverage::RunEnd.Deadline)
        == "target exceeded its deadline before the run completed");
    assert(coverage::run_end_error(coverage::RunEnd.Cancelled)
        == "target was cancelled before the run completed");
    assert(coverage::target_status(coverage::RunEnd.Completed) == coverage::TargetStatus.Complete);
    assert(coverage::target_status(coverage::RunEnd.Failed) == coverage::TargetStatus.Incomplete);
    assert(coverage::target_status(coverage::RunEnd.Deadline) == coverage::TargetStatus.Incomplete);
    assert(coverage::target_status(coverage::RunEnd.Cancelled) == coverage::TargetStatus.Incomplete);
}

fn check_fail(end: coverage::RunEnd, ready: bool, expected: coverage::TargetStatus,
    expected_error: const u8[:]) {
    with_collector("p") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "default",
            ready: ready,
        };
        if ready {
            plan.backend = coverage::Backend.Llvm;
            plan.compiler.append("/usr/bin/clang");
        }
        assert(!coverage::fail_target(collector, plan, "", end, "profile merge failed"));
        assert(collector.failure);
        assert(collector.targets.len == 1);
        assert(coverage::span_text(collector, collector.targets[0].target) == "default");
        assert(coverage::span_text(collector, collector.targets[0].error) == expected_error);
        assert(collector.targets[0].status == expected);
        if ready {
            assert(coverage::span_text(collector, collector.targets[0].compiler) == "/usr/bin/clang");
            assert(collector.targets[0].backend == coverage::Backend.Llvm);
        } else {
            assert(coverage::span_text(collector, collector.targets[0].compiler) == "");
            assert(collector.targets[0].backend == coverage::Backend.Unknown);
        }
    }
}

fn test_fail_target_status(outer: goosetest::Test&) {
    check_fail(coverage::RunEnd.Completed, true, coverage::TargetStatus.Failed,
        "profile merge failed");
    check_fail(coverage::RunEnd.Failed, true, coverage::TargetStatus.Incomplete,
        "target ended before the run completed");
    check_fail(coverage::RunEnd.Deadline, true, coverage::TargetStatus.Incomplete,
        "target exceeded its deadline before the run completed");
    check_fail(coverage::RunEnd.Cancelled, true, coverage::TargetStatus.Incomplete,
        "target was cancelled before the run completed");
    check_fail(coverage::RunEnd.Completed, false, coverage::TargetStatus.Failed,
        "profile merge failed");
}

fn check_map(project: u8[:], end: coverage::RunEnd, expected: coverage::TargetStatus,
    expected_error: const u8[:]) {
    with_collector(project[..]) {
        collector =>
        var plan = prepared_plan(collector, "default",
            str(project, "/goosetest_generated"));
        var parse_spans: coverage::SymbolSpan[>..] = [];
        var parse_names: u8[>..] = [];
        var parse_symbols: coverage::SymbolCount[>..] = [];
        var parse_warnings: coverage::Warning[>..] = [];
        var parse = coverage::ParseBuffers {
            spans: parse_spans,
            names: parse_names,
            symbols: parse_symbols,
            warnings: parse_warnings,
        };
        var source_functions: coverage::SourceFunction[>..] = [];
        var source_names: u8[>..] = [];
        var source_warnings: coverage::Warning[>..] = [];
        var index = coverage::SourceIndexBuffers {
            functions: source_functions,
            names: source_names,
            warnings: source_warnings,
        };
        var mapped_functions: coverage::FunctionCoverage[>..] = [];
        var mapped_files: const u8[:][>..] = [];
        var mapping_warnings: coverage::Warning[>..] = [];
        var mapping = coverage::MappingBuffers {
            functions: mapped_functions,
            files: mapped_files,
            warnings: mapping_warnings,
        };
        var compiled_paths: u8[>..] = [];
        var compiled_spans: coverage::CompiledSpan[>..] = [];
        var compiled_files: const u8[:][>..] = [];
        var compiled_warnings: coverage::Warning[>..] = [];
        var compiled_targets: u8[>..] = [];
        var compiled = coverage::CompiledBuffers {
            paths: compiled_paths,
            spans: compiled_spans,
            files: compiled_files,
            warnings: compiled_warnings,
            targets: compiled_targets,
        };
        var input = coverage::MapInput {
            parse: parse,
            index: index,
            mapping: mapping,
            compiled: compiled,
        };
        assert(coverage::map_target(collector, plan, end, input));
        assert(collector.targets.len == 1);
        assert(coverage::span_text(collector, collector.targets[0].target) == "default");
        assert(coverage::span_text(collector, collector.targets[0].compiler) == "/usr/bin/clang");
        assert(coverage::span_text(collector, collector.targets[0].error) == expected_error);
        assert(collector.targets[0].status == expected);
        assert(collector.targets[0].backend == coverage::Backend.Llvm);
        assert(collector.targets[0].hit_count == 0);
    }
}

fn test_map_target_status(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    filesystem_support::directory(project, "goosetest_generated");
    filesystem_support::directory(project, "goosetest_generated/coverage");
    filesystem_support::directory(project, "goosetest_generated/coverage/default");
    filesystem_support::directory(project, "goosetest_generated/coverage/default/debug");
    filesystem_support::write(project,
        "goosetest_generated/coverage/default/debug/export.json",
        "{\"data\":[{\"functions\":[{\"name\":\"sample_called_g1\",\"count\":2}]}]}");
    check_map(project, coverage::RunEnd.Completed, coverage::TargetStatus.Complete, "");
    check_map(project, coverage::RunEnd.Failed, coverage::TargetStatus.Incomplete,
        "target ended before the run completed");
    check_map(project, coverage::RunEnd.Deadline, coverage::TargetStatus.Incomplete,
        "target exceeded its deadline before the run completed");
    check_map(project, coverage::RunEnd.Cancelled, coverage::TargetStatus.Incomplete,
        "target was cancelled before the run completed");
}

fn gcov_plan(collector: coverage::Collector&, workspace: const u8[:]) -> coverage::TargetPlan {
    var plan = coverage::TargetPlan {
        target: "default",
        ready: true,
        backend: coverage::Backend.Gcov,
    };
    coverage::fill_paths(collector, plan, workspace, "/cache/ws/default/tests");
    plan.compiler.append("/toolchain/bin/gcc-16");
    coverage::make_coverage_dirs(collector, plan, workspace);
    return plan;
}

fn test_gcov_collection_is_reported(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let workspace = str(scratch, "/workspace");
    assert(make_dir(workspace));
    let limits = process::Limits {
        deadline_ms: 1000,
        grace_ms: 0,
    };
    with_collector(project[..]) {
        collector =>
        var absent = coverage::TargetPlan {
            target: "default",
            ready: true,
            backend: coverage::Backend.Gcov,
        };
        coverage::fill_paths(collector, absent, workspace[..], "/cache/ws/default/tests");
        absent.compiler.append("/toolchain/bin/gcc-16");
        assert(!coverage::collect(collector, absent, "", coverage::RunEnd.Completed, limits));
        assert(coverage::span_text(collector, collector.targets[0].error)
            == "gcov profile directory is missing");
        var plan = gcov_plan(collector, workspace[..]);
        assert(!coverage::collect(collector, plan, "", coverage::RunEnd.Completed, limits));
        assert(coverage::span_text(collector, collector.targets[1].error)
            == "no gcov profile data was written");
        filesystem_support::write(workspace, "coverage/default/debug/profiles/tests-run.gcda",
            "profile");
        assert(!coverage::collect(collector, plan, "", coverage::RunEnd.Completed, limits));
        assert(coverage::span_text(collector, collector.targets[2].error)
            == "generated C file is missing");
        assert(coverage::span_text(collector, collector.targets[2].compiler)
            == "/toolchain/bin/gcc-16");
        assert(collector.targets[2].backend == coverage::Backend.Gcov);
        assert(collector.targets[2].status == coverage::TargetStatus.Failed);
        assert(collector.failure);
        assert(collector.targets.len == 3);
    }
}
