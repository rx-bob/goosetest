// Default-on runner tests cover report writing, opt-out, overrides, and status policy.
namespace coverage_runner_test;

import std;

import goosetest;
import src.coverage.collector;
import src.coverage.model;
import src.coverage.runner;
import test_support.filesystem;
import test_support.selfhost;

fn with_collector<F>(project: const u8[:], output: const u8[:], strict: bool, enabled: bool) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: enabled,
            project: project,
            output: output,
            strict: strict,
        }, arena, hits, files, targets);
    F(collector);
}

fn add_synthetic(collector: coverage::Collector&) {
    let files: const u8[:][1] = ["src/sample.goose"];
    let functions: coverage::FunctionHit[1] = [coverage::FunctionHit {
            qualified_name: "sample::covered",
            file: "src/sample.goose",
            line: 2,
            hits: 3,
        }];
    coverage::add_result(collector, coverage::ProviderResult {
            target: "default",
            profile: "debug",
            compiler: "/usr/bin/clang",
            backend: coverage::Backend.Llvm,
            accuracy: coverage::Accuracy.Exact,
            status: coverage::TargetStatus.Complete,
            files: files,
            functions: functions,
        });
}

fn test_default_writes_report(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/goose.json", false, true) {
        collector =>
        add_synthetic(collector);
        let completion = coverage::finish_report(collector, 0);
        assert(completion.status == 0);
        assert(completion.written);
        assert(completion.covered == 1);
        assert(completion.functions == 1);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(find(report[..], "\"schema_version\":1") >= 0);
        assert(find(report[..], "\"functions\":1,\"covered\":1,\"hits\":3") >= 0);
    }
}

fn test_no_coverage_skips(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    filesystem_support::directory(project, "coverage");
    filesystem_support::write(project, "coverage/goose.json", "old report");
    with_collector(project[..], "coverage/goose.json", false, false) {
        collector =>
        let completion = coverage::finish_report(collector, 1);
        assert(completion.status == 1);
        assert(!completion.written);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(report == "old report");
    }
}

fn test_summary_line(outer: goosetest::Test&) {
    assert(coverage::summary_line(3, 3, "coverage/goose.json")
        == "Coverage: 3/3 functions (100.00%) -> coverage/goose.json\n");
    assert(coverage::summary_line(2, 3, "coverage/goose.json")
        == "Coverage: 2/3 functions (66.66%) -> coverage/goose.json\n");
    assert(coverage::summary_line(1, 8, "out.json")
        == "Coverage: 1/8 functions (12.50%) -> out.json\n");
    assert(coverage::summary_line(0, 0, "coverage/goose.json")
        == "Coverage: 0/0 functions (0.00%) -> coverage/goose.json\n");
    assert(coverage::summary_line(1, 1, "custom/nested/report.json")
        == "Coverage: 1/1 functions (100.00%) -> custom/nested/report.json\n");
}

fn test_output_override(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "custom/nested/report.json", false, true) {
        collector =>
        add_synthetic(collector);
        let completion = coverage::finish_report(collector, 0);
        assert(completion.status == 0);
        assert(completion.written);
        assert(completion.covered == 1);
        assert(completion.functions == 1);
        assert(file_exists(str(project, "/custom/nested/report.json")));
        assert(!file_exists(str(project, "/coverage/goose.json")));
        var report: u8[>..] = [];
        assert(read_file(str(project, "/custom/nested/report.json"), report));
        assert(find(report[..], "\"schema_version\":1") >= 0);
        assert(find(report[..], "\"functions\":1,\"covered\":1,\"hits\":3") >= 0);
    }
}

fn test_non_strict_status(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/goose.json", false, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
        let passing = coverage::finish_report(collector, 0);
        assert(passing.status == 0);
        assert(passing.written);
        let failing = coverage::finish_report(collector, 1);
        assert(failing.status == 1);
        assert(failing.written);
        let incomplete_run = coverage::finish_report(collector, 2);
        assert(incomplete_run.status == 2);
        assert(incomplete_run.written);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(find(report[..], "\"incomplete\":true") >= 0);
    }
}

fn test_strict_status(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/goose.json", true, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
        let completion = coverage::finish_report(collector, 0);
        assert(completion.status == 2);
        assert(completion.written);
    }
}
