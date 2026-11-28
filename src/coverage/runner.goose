// Default-on coverage collection: per-target artifacts, one merge, one report write.
namespace coverage;

import os;
import std;

import src.coverage.collector;
import src.coverage.json;
import src.coverage.merge;
import src.coverage.model;
import src.coverage.performance;

fn materialize_results(collector: Collector&, results: ProviderResult[>..]&,
    hits: FunctionHit[>..]&, files: const u8[:][>..]&) {
    for target in collector.targets {
        var index = target.hit_start;
        let end = target.hit_start + target.hit_count;
        while index < end {
            let hit = collector.hits[index];
            hits.push(FunctionHit {
                    qualified_name: span_text(collector, hit.name),
                    file: span_text(collector, hit.file),
                    line: hit.line,
                    hits: hit.hits
                });
            index += 1;
        }
    }
    for target in collector.targets {
        var index = target.file_start;
        let end = target.file_start + target.file_count;
        while index < end {
            files.push(span_text(collector, collector.files[index]));
            index += 1;
        }
    }
    for target in collector.targets {
        results.push(ProviderResult {
                target: span_text(collector, target.target),
                profile: span_text(collector, target.profile),
                compiler: span_text(collector, target.compiler),
                backend: target.backend,
                accuracy: target.accuracy,
                status: target.status,
                error: span_text(collector, target.error),
                files: files[target.file_start..target.file_start + target.file_count],
                functions: hits[target.hit_start..target.hit_start + target.hit_count]
            });
    }
}

fn summary_line(covered: i64, functions: i64, path: const u8[:]) -> u8[>..] {
    return str("Coverage: ", covered, "/", functions, " functions (",
        percent_text(covered, functions), "%) -> ", path, "\n");
}

// SOURCE_DATE_EPOCH (Unix seconds) makes a report reproducible for identical inputs.
// Only non-negative decimal values with no sign or padding are accepted; an invalid value
// is ignored with a warning so a typo cannot silently pin generated_at to the wrong time.
fn parse_epoch(value: const u8[:]) -> i64 {
    if value.len == 0 || value.len > 18 {
        return -1;
    }
    var total: i64 = 0;
    for c in value {
        if c < '0' || c > '9' {
            return -1;
        }
        total = total * 10 + (c - '0');
    }
    return total;
}

fn epoch_seconds(configured: i64) -> i64 {
    if configured >= 0 {
        return configured;
    }
    var raw: u8[>..] = [];
    if env("SOURCE_DATE_EPOCH", raw) && raw.len > 0 {
        let parsed = parse_epoch(raw[..]);
        if parsed >= 0 {
            return parsed;
        }
        write_stderr(str("WARNING: coverage: SOURCE_DATE_EPOCH must be a non-negative ",
            "decimal integer of Unix seconds; using the wall clock\n"));
    }
    return time_ns() / 1000000000;
}

fn apply_metadata(collector: Collector&, report: Report&) {
    report.tool = "goosetest";
    report.generated_at = epoch_seconds(collector.config.epoch);
    report.project = collector.config.project;
    report.profile = collector.config.profile;
    report.suite = collector.config.suite;
    report.filtered = collector.config.filtered;
    report.filter = collector.config.filter;
    report.fail_fast = collector.config.fail_fast;
}

fn finish_report(collector: Collector&, test_status: i32, skipped: bool = false) -> Completion {
    var completion = Completion {
        status: test_status,
        path: collector.config.output,
    };
    if !collector.config.enabled {
        return completion;
    }
    if collector.published {
        // The report is published at most once per run, after the target loop.
        return completion;
    }
    var results: ProviderResult[>..] = [];
    var hits: FunctionHit[>..] = [];
    var files: const u8[:][>..] = [];
    materialize_results(collector, results, hits, files);
    var merge_files: FileCoverage[>..] = [];
    var merge_functions: FunctionCoverage[>..] = [];
    var target_files: FileCoverage[>..] = [];
    var target_functions: FunctionCoverage[>..] = [];
    var targets: TargetCoverage[>..] = [];
    var warnings: Warning[>..] = [];
    var merge_hits: FunctionHit[>..] = [];
    var kept: FunctionHit[>..] = [];
    var union_hits: FunctionHit[>..] = [];
    var groups: FileGroup[>..] = [];
    var bounds: TargetBounds[>..] = [];
    var paths: const u8[:][>..] = [];
    var buffers = Buffers {
        files: merge_files,
        functions: merge_functions,
        target_files: target_files,
        target_functions: target_functions,
        targets: targets,
        warnings: warnings,
        hits: merge_hits,
        kept: kept,
        union_hits: union_hits,
        groups: groups,
        bounds: bounds,
        paths: paths,
    };
    var report = merge(results[..], buffers);
    apply_metadata(collector, report);
    // Coverage was enabled but the run produced no provider record at all. Writing an
    // explicit incomplete, zero-function report keeps this run's outcome in the file, so a
    // previous successful report can never survive as if it were current.
    let no_data = results.len == 0;
    if no_data {
        push_warning(buffers, "no_provider_data", "", "coverage produced no provider data");
        report.warnings = buffers.warnings;
    }
    // A target skipped by fail-fast (or by a prior fatal target) produced no coverage data.
    // It stays out of targets[] per the per-target rule; the report is marked incomplete
    // instead of pretending the selected set completed.
    report.incomplete = report.incomplete || collector.failure || skipped || no_data;
    for warning in report.warnings {
        warn_mapping(warning);
    }
    var bytes: u8[>..] = [];
    let rendered = render(report, bytes);
    var written = false;
    if rendered == Error.None {
        written = publish_report(collector, bytes[..]);
    }
    let failed = collector.failure || no_data || buffers.error != Error.None
        || rendered != Error.None || !written;
    if buffers.error != Error.None || rendered != Error.None {
        warn_failure("report", "cannot render the coverage report");
    } else if !written {
        warn_failure("report", "cannot write the coverage report");
    }
    // Strict mode turns coverage errors into status 2. A genuine cancellation keeps its
    // 128+signal status: a coverage gate must never turn a signal into a plain failure.
    completion.status = if failed && collector.config.strict && test_status < 128 {
        2
    } else {
        test_status
    };
    completion.covered = report.summary.covered;
    completion.functions = report.summary.functions;
    completion.written = written;
    return completion;
}
