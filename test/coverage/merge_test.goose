// Merge tests use synthetic provider results; no compiler or native adapter is involved.
namespace coverage_merge_test;

import goosetest;
import src.coverage.merge;
import src.coverage.model;

fn hit(name: u8[:], file: u8[:], line: i64, hits: i64) -> coverage::FunctionHit {
    return coverage::FunctionHit {
        qualified_name: name,
        file: file,
        line: line,
        hits: hits,
    };
}

fn provider(
    target: u8[:], files: const u8[:][>..]&, functions: coverage::FunctionHit[>..]&
) -> coverage::ProviderResult {
    return coverage::ProviderResult {
        target: target,
        profile: "debug",
        compiler: "clang",
        backend: coverage::Backend.Llvm,
        accuracy: coverage::Accuracy.Exact,
        status: coverage::TargetStatus.Complete,
        files: files,
        functions: functions,
    };
}

fn with_buffers<F>(limits: coverage::Limits = coverage::Limits {
    }) {
    var files: coverage::FileCoverage[>..] = [];
    var functions: coverage::FunctionCoverage[>..] = [];
    var target_files: coverage::FileCoverage[>..] = [];
    var target_functions: coverage::FunctionCoverage[>..] = [];
    var targets: coverage::TargetCoverage[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var hits: coverage::FunctionHit[>..] = [];
    var kept: coverage::FunctionHit[>..] = [];
    var union_hits: coverage::FunctionHit[>..] = [];
    var groups: coverage::FileGroup[>..] = [];
    var bounds: coverage::TargetBounds[>..] = [];
    var paths: const u8[:][>..] = [];
    var buffers = coverage::Buffers {
        limits: limits,
        files: files,
        functions: functions,
        target_files: target_files,
        target_functions: target_functions,
        targets: targets,
        warnings: warnings,
        hits: hits,
        kept: kept,
        union_hits: union_hits,
        groups: groups,
        bounds: bounds,
        paths: paths,
    };
    F(buffers);
}

fn test_union_two_targets(outer: goosetest::Test&) {
    with_buffers() {
        buffers =>
        var core_functions: coverage::FunctionHit[>..] = [];
        core_functions.push(hit("core::run", "src/core.goose", 3, 1));
        var core_files: const u8[:][>..] = [];
        core_files.push("src/core.goose");
        var extra_functions: coverage::FunctionHit[>..] = [];
        extra_functions.push(hit("extra::run", "src/extra.goose", 5, 2));
        var extra_files: const u8[:][>..] = [];
        extra_files.push("src/extra.goose");
        var results: coverage::ProviderResult[>..] = [];
        results.push(provider("b", extra_files, extra_functions));
        results.push(provider("a", core_files, core_functions));
        let report = coverage::merge(results, buffers);
        assert(buffers.error == coverage::Error.None);
        assert(!report.incomplete);
        assert(report.files.len == 2);
        assert(report.files[0].path == "src/core.goose");
        assert(report.files[1].path == "src/extra.goose");
        assert(report.files[0].functions.len == 1);
        assert(report.files[0].functions[0].qualified_name == "core::run");
        assert(report.summary.functions == 2);
        assert(report.summary.covered == 2);
        assert(report.summary.hits == 3);
        assert(report.targets.len == 2);
        assert(report.targets[0].name == "a");
        assert(report.targets[1].name == "b");
        assert(report.targets[0].summary.functions == 1);
        assert(report.targets[1].summary.functions == 1);
        assert(report.targets[0].files.len == 1);
        assert(report.targets[1].files.len == 1);
    }
}

fn test_overlapping_hits_sum(outer: goosetest::Test&) {
    with_buffers() {
        buffers =>
        var first_functions: coverage::FunctionHit[>..] = [];
        first_functions.push(hit("sample::run", "src/sample.goose", 4, 1));
        var first_files: const u8[:][>..] = [];
        first_files.push("src/sample.goose");
        var second_functions: coverage::FunctionHit[>..] = [];
        second_functions.push(hit("sample::run", "src/sample.goose", 4, 0));
        var second_files: const u8[:][>..] = [];
        second_files.push("src/sample.goose");
        var results: coverage::ProviderResult[>..] = [];
        results.push(provider("a", first_files, first_functions));
        results.push(provider("b", second_files, second_functions));
        let report = coverage::merge(results, buffers);
        assert(buffers.error == coverage::Error.None);
        assert(report.files.len == 1);
        assert(report.files[0].functions.len == 1);
        assert(report.files[0].functions[0].hits == 1);
        assert(report.files[0].functions[0].covered);
        assert(report.summary.functions == 1);
        assert(report.summary.covered == 1);
        assert(report.summary.hits == 1);
        assert(report.targets[0].summary.hits == 1);
        assert(report.targets[1].summary.hits == 0);
        assert(report.targets[1].summary.covered == 0);
    }
}

fn test_zero_hits_retained(outer: goosetest::Test&) {
    with_buffers() {
        buffers =>
        var functions: coverage::FunctionHit[>..] = [];
        functions.push(hit("zero::run", "src/zero.goose", 7, 0));
        var files: const u8[:][>..] = [];
        files.push("src/empty.goose");
        files.push("src/zero.goose");
        var results: coverage::ProviderResult[>..] = [];
        results.push(provider("only", files, functions));
        let report = coverage::merge(results, buffers);
        assert(report.files.len == 2);
        assert(report.files[0].path == "src/empty.goose");
        assert(report.files[0].functions.len == 0);
        assert(report.files[1].path == "src/zero.goose");
        assert(report.files[1].functions.len == 1);
        assert(report.files[1].functions[0].hits == 0);
        assert(!report.files[1].functions[0].covered);
        assert(report.summary.functions == 1);
        assert(report.summary.covered == 0);
        assert(report.targets[0].files.len == 2);
        assert(report.targets[0].files[0].functions.len == 0);
        assert(report.summary.hits == 0);
        assert(coverage::percent_text(report.summary.covered, report.summary.functions) == "0.00");
    }
}

fn test_incomplete_propagation(outer: goosetest::Test&) {
    with_buffers() {
        buffers =>
        var complete_functions: coverage::FunctionHit[>..] = [];
        complete_functions.push(hit("run::ok", "src/ok.goose", 2, 1));
        var complete_files: const u8[:][>..] = [];
        complete_files.push("src/ok.goose");
        var partial_functions: coverage::FunctionHit[>..] = [];
        partial_functions.push(hit("run::partial", "src/partial.goose", 3, 0));
        var partial_files: const u8[:][>..] = [];
        partial_files.push("src/partial.goose");
        var failed_functions: coverage::FunctionHit[>..] = [];
        var failed_files: const u8[:][>..] = [];
        var complete = provider("a", complete_files, complete_functions);
        var partial = provider("b", partial_files, partial_functions);
        partial.status = coverage::TargetStatus.Incomplete;
        partial.error = "timeout";
        var failed = provider("c", failed_files, failed_functions);
        failed.status = coverage::TargetStatus.Failed;
        failed.error = "crash";
        var results: coverage::ProviderResult[>..] = [];
        results.push(complete);
        results.push(partial);
        results.push(failed);
        let report = coverage::merge(results, buffers);
        assert(report.incomplete);
        assert(report.targets.len == 3);
        assert(report.targets[0].status == coverage::TargetStatus.Complete);
        assert(report.targets[1].status == coverage::TargetStatus.Incomplete);
        assert(report.targets[1].error == "timeout");
        assert(report.targets[2].status == coverage::TargetStatus.Failed);
        assert(report.targets[2].error == "crash");
        assert(report.summary.functions == 2);
    }
}

fn accuracy_case(second: coverage::Accuracy, expected: coverage::Accuracy) {
    with_buffers() {
        buffers =>
        var first_functions: coverage::FunctionHit[>..] = [];
        first_functions.push(hit("run::a", "src/a.goose", 2, 1));
        var first_files: const u8[:][>..] = [];
        first_files.push("src/a.goose");
        var second_functions: coverage::FunctionHit[>..] = [];
        second_functions.push(hit("run::b", "src/b.goose", 3, 1));
        var second_files: const u8[:][>..] = [];
        second_files.push("src/b.goose");
        var first = provider("a", first_files, first_functions);
        var other = provider("b", second_files, second_functions);
        other.accuracy = second;
        var results: coverage::ProviderResult[>..] = [];
        results.push(first);
        results.push(other);
        let report = coverage::merge(results, buffers);
        assert(report.accuracy == expected);
        assert(report.targets[0].accuracy == coverage::Accuracy.Exact);
        assert(report.targets[1].accuracy == second);
    }
}

fn test_mixed_accuracy(outer: goosetest::Test&) {
    accuracy_case(coverage::Accuracy.Exact, coverage::Accuracy.Exact);
    accuracy_case(coverage::Accuracy.Approximate, coverage::Accuracy.Mixed);
    accuracy_case(coverage::Accuracy.Mixed, coverage::Accuracy.Mixed);
}

fn ambiguous_files_case() {
    with_buffers() {
        buffers =>
        var functions: coverage::FunctionHit[>..] = [];
        functions.push(hit("dup::run", "src/a.goose", 1, 1));
        functions.push(hit("dup::run", "src/b.goose", 2, 1));
        var files: const u8[:][>..] = [];
        files.push("src/a.goose");
        files.push("src/b.goose");
        var results: coverage::ProviderResult[>..] = [];
        results.push(provider("only", files, functions));
        let report = coverage::merge(results, buffers);
        assert(buffers.error == coverage::Error.None);
        assert(report.warnings.len == 1);
        assert(report.warnings[0].code == "ambiguous_function");
        assert(report.warnings[0].target == "only");
        assert(report.warnings[0].message == "dup::run");
        assert(report.summary.functions == 0);
        assert(report.files.len == 2);
        assert(report.files[0].functions.len == 0);
        assert(report.files[1].functions.len == 0);
    }
}

fn duplicate_same_file_case() {
    with_buffers() {
        buffers =>
        var functions: coverage::FunctionHit[>..] = [];
        functions.push(hit("one::run", "src/one.goose", 5, 1));
        functions.push(hit("one::run", "src/one.goose", 2, 3));
        var files: const u8[:][>..] = [];
        files.push("src/one.goose");
        var results: coverage::ProviderResult[>..] = [];
        results.push(provider("only", files, functions));
        let report = coverage::merge(results, buffers);
        assert(report.warnings.len == 0);
        assert(report.files[0].functions.len == 1);
        assert(report.files[0].functions[0].hits == 4);
        assert(report.files[0].functions[0].line == 2);
        assert(report.files[0].functions[0].covered);
    }
}

// Two configured targets each compile their own entry main. Distinct files make the two
// mains different declarations, so the union keeps both and sums only the shared function.
fn cross_target_entry_mains_case() {
    with_buffers() {
        buffers =>
        var first_functions: coverage::FunctionHit[>..] = [];
        first_functions.push(hit("main", "core.goose", 4, 1));
        first_functions.push(hit("shared::called", "src/shared.goose", 2, 2));
        var first_files: const u8[:][>..] = [];
        first_files.push("core.goose");
        first_files.push("src/shared.goose");
        var second_functions: coverage::FunctionHit[>..] = [];
        second_functions.push(hit("main", "extra.goose", 4, 1));
        second_functions.push(hit("shared::called", "src/shared.goose", 2, 0));
        var second_files: const u8[:][>..] = [];
        second_files.push("extra.goose");
        second_files.push("src/shared.goose");
        var results: coverage::ProviderResult[>..] = [];
        results.push(provider("b", second_files, second_functions));
        results.push(provider("a", first_files, first_functions));
        let report = coverage::merge(results, buffers);
        assert(buffers.error == coverage::Error.None);
        assert(report.warnings.len == 0);
        assert(report.summary.functions == 3);
        assert(report.summary.covered == 3);
        assert(report.summary.hits == 4);
        assert(report.files.len == 3);
        assert(report.files[0].path == "core.goose");
        assert(report.files[0].functions.len == 1);
        assert(report.files[0].functions[0].qualified_name == "main");
        assert(report.files[0].functions[0].hits == 1);
        assert(report.files[1].path == "extra.goose");
        assert(report.files[1].functions.len == 1);
        assert(report.files[1].functions[0].qualified_name == "main");
        assert(report.files[1].functions[0].hits == 1);
        assert(report.files[2].path == "src/shared.goose");
        assert(report.files[2].functions.len == 1);
        assert(report.files[2].functions[0].qualified_name == "shared::called");
        assert(report.files[2].functions[0].hits == 2);
        assert(report.targets[0].name == "a");
        assert(report.targets[0].summary.functions == 2);
        assert(report.targets[0].files.len == 2);
        assert(report.targets[1].name == "b");
        assert(report.targets[1].summary.functions == 2);
        assert(report.targets[1].files.len == 2);
    }
}

fn test_ambiguous_duplicate(outer: goosetest::Test&) {
    ambiguous_files_case();
    duplicate_same_file_case();
    cross_target_entry_mains_case();
}
