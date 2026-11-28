// Coverage schema rejects invalid counts and out-of-budget records before any writer runs.
namespace coverage_model_test;

import goosetest;
import src.coverage.model;

fn file(
    path: u8[:], functions: coverage::FunctionCoverage[>..]&
) -> coverage::FileCoverage {
    return coverage::FileCoverage {
        path: path,
        summary: coverage::summarize(functions),
        functions: functions,
    };
}

fn report_with(
    files: coverage::FileCoverage[>..]&,
    warnings: coverage::Warning[>..]&,
    targets: coverage::TargetCoverage[>..]&
) -> coverage::Report {
    return coverage::Report {
        tool: "goosetest",
        project: "sample",
        profile: "debug",
        suite: "unit",
        warnings: warnings,
        summary: coverage::summarize_files(files),
        targets: targets,
        files: files,
    };
}

fn error_for(name: u8[:], line: i64, hits: i64, covered: bool) -> coverage::Error {
    var functions: coverage::FunctionCoverage[>..] = [];
    functions.push(coverage::FunctionCoverage {
            qualified_name: name,
            line: line,
            hits: hits,
            covered: covered
        });
    var files: coverage::FileCoverage[>..] = [];
    files.push(file("x.goose", functions));
    var warnings: coverage::Warning[>..] = [];
    var targets: coverage::TargetCoverage[>..] = [];
    let report = report_with(files, warnings, targets);
    return coverage::validate(report);
}

fn test_zero_functions(outer: goosetest::Test&) {
    let empty: coverage::FunctionCoverage[0] = [];
    let summary = coverage::summarize(empty);
    assert(summary.functions == 0);
    assert(summary.covered == 0);
    assert(summary.hits == 0);
    assert(coverage::percent_hundredths(0, 0) == 0);
    assert(coverage::percent_text(0, 0) == "0.00");
    assert(coverage::percent_text(0, 7) == "0.00");
}

fn test_summary_percentages(outer: goosetest::Test&) {
    var entries: coverage::FunctionCoverage[>..] = [];
    entries.push(coverage::FunctionCoverage {
            qualified_name: "a",
            line: 1,
            hits: 0
        });
    entries.push(coverage::FunctionCoverage {
            qualified_name: "b",
            line: 2,
            hits: 2,
            covered: true
        });
    entries.push(coverage::FunctionCoverage {
            qualified_name: "c",
            line: 3,
            hits: 3,
            covered: true
        });
    let summary = coverage::summarize(entries);
    assert(summary.functions == 3);
    assert(summary.covered == 2);
    assert(summary.hits == 5);
    var files: coverage::FileCoverage[>..] = [];
    files.push(file("a.goose", entries));
    let total = coverage::summarize_files(files);
    assert(total.functions == summary.functions);
    assert(total.covered == summary.covered);
    assert(total.hits == summary.hits);
    assert(coverage::percent_hundredths(2, 3) == 6666);
    assert(coverage::percent_text(1, 3) == "33.33");
    assert(coverage::percent_text(2, 3) == "66.66");
    assert(coverage::percent_text(3, 3) == "100.00");
    assert(coverage::percent_text(1, 8) == "12.50");
    assert(coverage::percent_text(199, 200) == "99.50");
    assert(coverage::validate_summary(summary) == coverage::Error.None);
}

fn test_deterministic_ordering(outer: goosetest::Test&) {
    assert(coverage::compare_bytes("a", "a") == 0);
    assert(coverage::compare_bytes("a", "aa") < 0);
    assert(coverage::compare_bytes("b", "a") > 0);
    var entries: coverage::FunctionCoverage[>..] = [];
    entries.push(coverage::FunctionCoverage {
            qualified_name: "b",
            line: 9,
            hits: 1,
            covered: true
        });
    entries.push(coverage::FunctionCoverage {
            qualified_name: "a",
            line: 9,
            hits: 0
        });
    entries.push(coverage::FunctionCoverage {
            qualified_name: "a",
            line: 3,
            hits: 2,
            covered: true
        });
    coverage::sort_functions(entries);
    coverage::sort_functions(entries);
    assert(entries[0].qualified_name == "a");
    assert(entries[0].line == 3);
    assert(entries[1].qualified_name == "a");
    assert(entries[1].line == 9);
    assert(entries[2].qualified_name == "b");
    var functions: coverage::FunctionCoverage[>..] = [];
    var files: coverage::FileCoverage[>..] = [];
    files.push(coverage::FileCoverage {
            path: "z.goose",
            functions: functions
        });
    files.push(coverage::FileCoverage {
            path: "a.goose",
            functions: functions
        });
    files.push(coverage::FileCoverage {
            path: "m.goose",
            functions: functions
        });
    coverage::sort_files(files);
    coverage::sort_files(files);
    assert(files[0].path == "a.goose");
    assert(files[1].path == "m.goose");
    assert(files[2].path == "z.goose");
    var targets: coverage::TargetCoverage[>..] = [];
    targets.push(coverage::TargetCoverage {
            name: "z",
            files: files
        });
    targets.push(coverage::TargetCoverage {
            name: "a",
            files: files
        });
    targets.push(coverage::TargetCoverage {
            name: "m",
            files: files
        });
    coverage::sort_targets(targets);
    coverage::sort_targets(targets);
    assert(targets[0].name == "a");
    assert(targets[1].name == "m");
    assert(targets[2].name == "z");
}

fn assert_name_and_warning_limits(report: coverage::Report) {
    assert(coverage::validate(report, coverage::Limits {
            max_name_bytes: 4,
            ..
        }) == coverage::Error.NameLimit);
    var warnings: coverage::Warning[>..] = [];
    warnings.push(coverage::Warning {
            code: "ambiguous",
            target: "core",
            message: "duplicate qualified name"
        });
    var files: coverage::FileCoverage[>..] = [];
    var targets: coverage::TargetCoverage[>..] = [];
    let warned = report_with(files, warnings, targets);
    assert(coverage::validate(warned, coverage::Limits {
            max_warnings: 0,
            ..
        }) == coverage::Error.WarningLimit);
    assert(coverage::validate(warned) == coverage::Error.None);
}

fn assert_output_limit() {
    let limits = coverage::Limits {
        max_json_bytes: 10,
        ..
    };
    assert(coverage::check_output_bytes(limits, 10) == coverage::Error.None);
    assert(coverage::check_output_bytes(limits, 11) == coverage::Error.OutputLimit);
    assert(coverage::check_output_bytes(limits, -1) == coverage::Error.NegativeCount);
    assert(coverage::check_output_bytes(coverage::Limits {
            max_json_bytes: -1,
            ..
        }, 0) == coverage::Error.InvalidLimits);
}

fn test_limit_rejection(outer: goosetest::Test&) {
    var functions: coverage::FunctionCoverage[>..] = [];
    functions.push(coverage::FunctionCoverage {
            qualified_name: "sample::run",
            line: 3,
            hits: 1,
            covered: true
        });
    var files: coverage::FileCoverage[>..] = [];
    files.push(file("src/sample.goose", functions));
    var warnings: coverage::Warning[>..] = [];
    var targets: coverage::TargetCoverage[>..] = [];
    targets.push(coverage::TargetCoverage {
            name: "core",
            files: files,
            summary: coverage::summarize(functions)
        });
    var report = report_with(files, warnings, targets);
    assert(coverage::validate(report) == coverage::Error.None);
    assert(coverage::validate(report, coverage::Limits {
            max_files: -1,
            ..
        }) == coverage::Error.InvalidLimits);
    assert(coverage::validate(report, coverage::Limits {
            max_files: 0,
            ..
        }) == coverage::Error.FileLimit);
    assert(coverage::validate(report, coverage::Limits {
            max_functions: 0,
            ..
        }) == coverage::Error.FunctionLimit);
    var renamed = report;
    renamed.schema_version = 2;
    assert(coverage::validate(renamed) == coverage::Error.InvalidSchemaVersion);
    var negative = report;
    negative.summary.hits = -1;
    assert(coverage::validate(negative) == coverage::Error.NegativeCount);
    var exceeded = report;
    exceeded.summary.functions = 0;
    exceeded.summary.covered = 1;
    assert(coverage::validate(exceeded) == coverage::Error.CoveredExceedsFunctions);
    assert(error_for("x", 1, -1, false) == coverage::Error.NegativeCount);
    assert(error_for("x", -1, 0, false) == coverage::Error.NegativeCount);
    assert(error_for("x", 1, 0, true) == coverage::Error.CoveredMismatch);
    assert(error_for("x", 1, 2, false) == coverage::Error.CoveredMismatch);
    assert(error_for("x", 1, 2, true) == coverage::Error.None);
    assert_name_and_warning_limits(report);
    assert_output_limit();
}

fn test_schema_labels(outer: goosetest::Test&) {
    assert(coverage::accuracy_text(coverage::Accuracy.Exact) == "exact");
    assert(coverage::accuracy_text(coverage::Accuracy.Approximate) == "approximate");
    assert(coverage::accuracy_text(coverage::Accuracy.Mixed) == "mixed");
    assert(coverage::backend_text(coverage::Backend.Llvm) == "llvm");
    assert(coverage::backend_text(coverage::Backend.Gcov) == "gcov");
    assert(coverage::backend_text(coverage::Backend.Unknown) == "unknown");
    assert(coverage::status_text(coverage::TargetStatus.Complete) == "complete");
    assert(coverage::status_text(coverage::TargetStatus.Incomplete) == "incomplete");
    assert(coverage::status_text(coverage::TargetStatus.Failed) == "failed");
    assert(coverage::status_text(coverage::TargetStatus.NotRun) == "not_run");
    assert(coverage::model_error_text(coverage::Error.None) == "");
    assert(coverage::model_error_text(coverage::Error.OutputLimit).len > 0);
}
