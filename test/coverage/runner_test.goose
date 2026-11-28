// Default-on runner tests cover report writing, opt-out, overrides, and status policy.
namespace coverage_runner_test;

import std;

import goosetest;
import src.arguments;
import src.coverage.collector;
import src.coverage.model;
import src.coverage.runner;
import src.execution.build;
import test_support.filesystem;
import test_support.selfhost;

fn with_collector<F>(project: const u8[:], output: const u8[:], strict: bool, enabled: bool,
    epoch: i64 = -1, filter: const u8[:] = "", suite: const u8[:] = "all",
    filtered: bool = false, fail_fast: bool = false) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: enabled,
            epoch: epoch,
            project: project,
            output: output,
            profile: "debug",
            suite: suite,
            filter: filter,
            filtered: filtered,
            fail_fast: fail_fast,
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
    }
    with_collector(project[..], "coverage/assertion.json", false, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
        let failing = coverage::finish_report(collector, 1);
        assert(failing.status == 1);
        assert(failing.written);
    }
    with_collector(project[..], "coverage/goose.json", false, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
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
    with_collector(project[..], "coverage/assertion-strict.json", true, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
        // Strict also gates a passing test run that produced a coverage error.
        let failing_tests = coverage::finish_report(collector, 1);
        assert(failing_tests.status == 2);
    }
    with_collector(project[..], "coverage/cancelled-strict.json", true, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
        // A genuine cancellation keeps 128+signal even under strict.
        let cancelled = coverage::finish_report(collector, 130);
        assert(cancelled.status == 130);
        assert(cancelled.written);
    }
    with_collector(project[..], "coverage/non-strict.json", false, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
        // Without strict the test status wins, including an assertion failure.
        let passing = coverage::finish_report(collector, 0);
        assert(passing.status == 0);
    }
    with_collector(project[..], "coverage/non-strict-assertion.json", false, true) {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
            "provider failed", "", coverage::Backend.Unknown);
        let failing = coverage::finish_report(collector, 1);
        assert(failing.status == 1);
    }
    with_collector(project[..], "coverage/no-data.json", true, true) {
        collector =>
        // No provider data is a coverage error under strict.
        let completion = coverage::finish_report(collector, 0);
        assert(completion.status == 2);
        assert(completion.written);
    }
    with_collector(project[..], "coverage/skipped-strict.json", true, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        // A skipped target is an incomplete run, not a coverage error, so strict keeps
        // the test status. Fail-fast implies a nonzero status before this point.
        let completion = coverage::finish_report(collector, 1, true);
        assert(completion.status == 1);
        assert(completion.written);
    }
}

fn add_target(collector: coverage::Collector&, target: const u8[:], entry: const u8[:],
    entry_hits: i64, shared_hits: i64) {
    let files: const u8[:][2] = [entry, "src/shared.goose"];
    let functions: coverage::FunctionHit[2] = [coverage::FunctionHit {
            qualified_name: "main",
            file: entry,
            line: 4,
            hits: entry_hits,
        }, coverage::FunctionHit {
            qualified_name: "shared::called",
            file: "src/shared.goose",
            line: 2,
            hits: shared_hits,
        }];
    coverage::add_result(collector, coverage::ProviderResult {
            target: target,
            profile: "debug",
            compiler: "/usr/bin/clang",
            backend: coverage::Backend.Llvm,
            accuracy: coverage::Accuracy.Exact,
            status: coverage::TargetStatus.Complete,
            files: files,
            functions: functions,
        });
}

// Two configured targets compile their own entry main plus one shared function. The union
// keeps both mains because they live in different files, and sums the shared function.
fn test_two_target_union(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/goose.json", false, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        add_target(collector, "extra", "extra.goose", 1, 0);
        let completion = coverage::finish_report(collector, 0);
        assert(completion.status == 0);
        assert(completion.written);
        assert(completion.covered == 3);
        assert(completion.functions == 3);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(find(report[..], "\"warnings\":[]") >= 0);
        assert(find(report[..], "\"summary\":{\"functions\":3,\"covered\":3,\"hits\":4") >= 0);
        assert(find(report[..], "\"name\":\"core\"") >= 0);
        assert(find(report[..], "\"name\":\"extra\"") >= 0);
        assert(find(report[..], "\"functions\":2,\"covered\":2,\"hits\":3") >= 0);
        assert(find(report[..], "\"functions\":2,\"covered\":1,\"hits\":1") >= 0);
        assert(find(report[..], "\"path\":\"core.goose\"") >= 0);
        assert(find(report[..], "\"path\":\"extra.goose\"") >= 0);
        assert(find(report[..], "\"path\":\"src/shared.goose\"") >= 0);
        assert(find(report[..], "ambiguous_function") < 0);
    }
}

// A target excluded by selection never reaches the collector, so it contributes no files,
// no functions, and no target record.
fn test_unselected_target_absent(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/goose.json", false, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        let completion = coverage::finish_report(collector, 0);
        assert(completion.written);
        assert(completion.functions == 2);
        assert(completion.covered == 2);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(find(report[..], "\"name\":\"core\"") >= 0);
        assert(find(report[..], "\"name\":\"extra\"") < 0);
        assert(find(report[..], "extra.goose") < 0);
        assert(find(report[..], "\"summary\":{\"functions\":2,\"covered\":2,\"hits\":3") >= 0);
    }
}

fn test_target_key_validation(outer: goosetest::Test&) {
    assert(coverage::target_key("") == "default");
    assert(coverage::valid_target_key("", false));
    assert(!coverage::valid_target_key("", true));
    assert(coverage::valid_target_key("core", true));
    assert(coverage::valid_target_key("core_2", true));
    assert(coverage::valid_target_key("default", true));
    assert(!coverage::valid_target_key("a/b", false));
    assert(!coverage::valid_target_key("a\\b", false));
    assert(!coverage::valid_target_key("/abs", false));
    assert(!coverage::valid_target_key("..", false));
    assert(!coverage::valid_target_key(".", false));
    assert(!coverage::valid_target_key("../escape", false));
    let nul_key: u8[3] = ['a', 0, 'b'];
    assert(!coverage::valid_target_key(nul_key[..], false));
    var longest: u8[>..] = [];
    for index in 0..48 {
        longest.push('x');
    }
    assert(coverage::valid_target_key(longest[..], true));
    longest.push('x');
    assert(!coverage::valid_target_key(longest[..], true));
}

fn test_source_date_epoch(outer: goosetest::Test&) {
    assert(coverage::parse_epoch("") == -1);
    assert(coverage::parse_epoch("0") == 0);
    assert(coverage::parse_epoch("1700000000") == 1700000000);
    assert(coverage::parse_epoch("-1") == -1);
    assert(coverage::parse_epoch("+1") == -1);
    assert(coverage::parse_epoch("12x") == -1);
    assert(coverage::parse_epoch(" 1") == -1);
    assert(coverage::parse_epoch("9999999999999999999") == -1);
    // The range is the compiler's own: clang rejects anything above 253402300799, so the
    // report must never pin a time the build would refuse.
    assert(coverage::parse_epoch("253402300799") == 253402300799);
    assert(coverage::parse_epoch("253402300800") == -1);
    assert(coverage::parse_epoch("999999999999") == -1);
    // No padding: a leading zero would make two spellings of one epoch render differently.
    assert(coverage::parse_epoch("007") == -1);
    assert(coverage::parse_epoch("001700000000") == -1);
}

// The same inputs and fixed epoch must render byte-identical JSON even when the targets
// are added in a different order.
fn test_deterministic_rendering(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/first.json", false, true, 1700000000) {
        first =>
        add_target(first, "core", "core.goose", 1, 2);
        add_target(first, "extra", "extra.goose", 1, 0);
        assert(coverage::finish_report(first, 0).written);
    }
    with_collector(project[..], "coverage/second.json", false, true, 1700000000) {
        second =>
        add_target(second, "extra", "extra.goose", 1, 0);
        add_target(second, "core", "core.goose", 1, 2);
        assert(coverage::finish_report(second, 0).written);
    }
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    assert(read_file(str(project, "/coverage/first.json"), first));
    assert(read_file(str(project, "/coverage/second.json"), second));
    assert(first == second);
    assert(find(first[..], "\"generated_at\":1700000000") >= 0);
}

// A filtered or non-all-suite run records the literal selection and the filtered flag.
fn test_filtered_flags(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/filtered.json", false, true, -1, "::test_first", "unit",
        true, false) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        let completion = coverage::finish_report(collector, 0);
        assert(completion.written);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/filtered.json"), report));
        assert(find(report[..], "\"filtered\":true") >= 0);
        assert(find(report[..], "\"filter\":\"::test_first\"") >= 0);
        assert(find(report[..], "\"suite\":\"unit\"") >= 0);
        assert(find(report[..], "\"incomplete\":false") >= 0);
    }
    with_collector(project[..], "coverage/unfiltered.json", false, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        assert(coverage::finish_report(collector, 0).written);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/unfiltered.json"), report));
        assert(find(report[..], "\"filtered\":false") >= 0);
        assert(find(report[..], "\"filter\":\"\"") >= 0);
        assert(find(report[..], "\"suite\":\"all\"") >= 0);
    }
}

// Fail-fast skips later targets: they stay out of targets[] but the run is not complete.
fn test_fail_fast_incomplete(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/completed.json", false, true, -1, "", "all", false, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        let completion = coverage::finish_report(collector, 1, false);
        assert(completion.status == 1);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/completed.json"), report));
        assert(find(report[..], "\"incomplete\":false") >= 0);
    }
    with_collector(project[..], "coverage/skipped.json", false, true, -1, "", "all", false, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        let completion = coverage::finish_report(collector, 1, true);
        assert(completion.status == 1);
        assert(completion.functions == 2);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/skipped.json"), report));
        assert(find(report[..], "\"fail_fast\":true") >= 0);
        assert(find(report[..], "\"incomplete\":true") >= 0);
        assert(find(report[..], "\"name\":\"core\"") >= 0);
        assert(find(report[..], "\"name\":\"extra\"") < 0);
        assert(find(report[..], "extra.goose") < 0);
    }
}

fn add_partial(collector: coverage::Collector&, target: const u8[:], entry: const u8[:],
    status: coverage::TargetStatus, error: const u8[:]) {
    let files: const u8[:][1] = [entry];
    let functions: coverage::FunctionHit[1] = [coverage::FunctionHit {
            qualified_name: "main",
            file: entry,
            line: 4,
            hits: 1,
        }];
    coverage::add_result(collector, coverage::ProviderResult {
            target: target,
            profile: "debug",
            compiler: "/usr/bin/clang",
            backend: coverage::Backend.Llvm,
            accuracy: coverage::Accuracy.Exact,
            status: status,
            error: error,
            files: files,
            functions: functions,
        });
}

// A crash, deadline, or cancellation keeps the profiles already written and marks the
// target partial with a deterministic error instead of dropping its hits.
fn test_partial_after_crash(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/partial.json", false, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        add_partial(collector, "extra", "extra.goose", coverage::TargetStatus.Incomplete,
            "target exceeded its deadline before the run completed");
        let completion = coverage::finish_report(collector, 2);
        assert(completion.status == 2);
        assert(completion.written);
        assert(completion.functions == 3);
        assert(completion.covered == 3);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/partial.json"), report));
        assert(find(report[..], "\"incomplete\":true") >= 0);
        assert(find(report[..], "\"name\":\"core\"") >= 0);
        assert(find(report[..], "\"name\":\"extra\"") >= 0);
        assert(find(report[..], "\"status\":\"complete\"") >= 0);
        assert(find(report[..], "\"status\":\"incomplete\"") >= 0);
        assert(find(report[..], "target exceeded its deadline before the run completed") >= 0);
        assert(find(report[..], "\"functions\":3,\"covered\":3,\"hits\":4") >= 0);
    }
    with_collector(project[..], "coverage/cancelled.json", false, true) {
        collector =>
        add_partial(collector, "default", "tests.goose", coverage::TargetStatus.Incomplete,
            "target was cancelled before the run completed");
        let completion = coverage::finish_report(collector, 130);
        assert(completion.status == 130);
        assert(completion.written);
        assert(completion.covered == 1);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/cancelled.json"), report));
        assert(find(report[..], "\"incomplete\":true") >= 0);
        assert(find(report[..], "target was cancelled before the run completed") >= 0);
    }
}

// An enabled run with no provider data replaces any previous report with an explicit
// incomplete zero-function document, so a stale success cannot look current.
fn test_no_data_not_stale(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    filesystem_support::directory(project, "coverage");
    filesystem_support::write(project, "coverage/goose.json",
        "{\"schema_version\":1,\"stale-marker\":true,\"summary\":{\"functions\":9}}\n");
    with_collector(project[..], "coverage/goose.json", false, true) {
        collector =>
        let completion = coverage::finish_report(collector, 2);
        assert(completion.written);
        assert(completion.functions == 0);
        assert(completion.covered == 0);
        assert(completion.status == 2);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(find(report[..], "stale-marker") < 0);
        assert(find(report[..], "\"incomplete\":true") >= 0);
        assert(find(report[..], "\"targets\":[]") >= 0);
        assert(find(report[..], "\"files\":[]") >= 0);
        assert(find(report[..], "\"summary\":{\"functions\":0,\"covered\":0,\"hits\":0") >= 0);
        assert(find(report[..], "\"code\":\"no_provider_data\"") >= 0);
        assert(find(report[..], "coverage produced no provider data") >= 0);
    }
}

// A test run that ends before the target loop has no target identity: it replaces the
// report with the same incomplete zero-record document, an explicit run_incomplete warning,
// and the literal selection flags. The CLI uses this for preflight aborts so a stale success
// cannot look current.
fn test_preflight_abort_document(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    filesystem_support::directory(project, "coverage");
    filesystem_support::write(project, "coverage/goose.json", "{\"stale-marker\":true}\n");
    with_collector(project[..], "coverage/goose.json", false, true, -1, "::missing", "unit", true,
        false) {
        collector =>
        let completion = coverage::finish_report(collector, 2, false,
            "run ended before any target executed");
        assert(completion.written);
        assert(completion.status == 2);
        assert(completion.functions == 0);
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(find(report[..], "stale-marker") < 0);
        assert(find(report[..], "\"incomplete\":true") >= 0);
        assert(find(report[..], "\"targets\":[]") >= 0);
        assert(find(report[..], "\"code\":\"run_incomplete\"") >= 0);
        assert(find(report[..], "run ended before any target executed") >= 0);
        assert(find(report[..], "\"filter\":\"::missing\"") >= 0);
        assert(find(report[..], "\"suite\":\"unit\"") >= 0);
        assert(find(report[..], "\"filtered\":true") >= 0);
    }
}

// Coverage and non-coverage builds use distinct cache partitions, and the plain path keeps
// its historical shape so toggling coverage is explicit and may rebuild.
fn test_cache_partition(outer: goosetest::Test&) {
    var plain: u8[>..] = [];
    assert(build::cache_home(plain, "/cache/ws", "default", arguments::Profile.Debug, false));
    assert(plain == "/cache/ws/goose_home/default/debug");
    var covered: u8[>..] = [];
    assert(build::cache_home(covered, "/cache/ws", "default", arguments::Profile.Debug, true));
    assert(covered == "/cache/ws/goose_home/default/debug-coverage");
    assert(covered != plain);
    var covered_optimized: u8[>..] = [];
    assert(build::cache_home(covered_optimized, "/cache/ws", "core",
        arguments::Profile.Optimized, true));
    assert(covered_optimized == "/cache/ws/goose_home/core/optimized-coverage");
    var plain_optimized: u8[>..] = [];
    assert(build::cache_home(plain_optimized, "/cache/ws", "core",
        arguments::Profile.Optimized, false));
    assert(plain_optimized == "/cache/ws/goose_home/core/optimized");
    assert(covered_optimized != plain_optimized);
    outer.assert_true(covered.len > plain.len);
}

// has_target is the guard that keeps a pre-coverage failure record from duplicating a
// record the target already produced.
fn test_has_target(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "coverage/goose.json", false, true) {
        collector =>
        add_target(collector, "core", "core.goose", 1, 2);
        assert(coverage::has_target(collector, "core"));
        assert(!coverage::has_target(collector, "extra"));
        assert(!coverage::has_target(collector, "default"));
    }
}
