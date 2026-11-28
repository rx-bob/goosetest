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
// The C compiler rejects epochs above 253402300799 and the report must never pin a time the
// compiler would refuse, so the parser accepts the same bounded range in canonical form:
// plain decimal digits only, no sign, spaces or leading zeros, up to MAX_EPOCH. Leading
// zeros are rejected for canonical output even though clang tolerates them. The CLI validates
// the variable (including a set-but-empty value) before any build, which keeps a typo from
// failing inside the compiler.
let MAX_EPOCH: i64 = 253402300799;

fn parse_epoch(value: const u8[:]) -> i64 {
    if value.len == 0 || value.len > 12 {
        return -1;
    }
    if value.len > 1 && value[0] == '0' {
        return -1;
    }
    var total: i64 = 0;
    for c in value {
        if c < '0' || c > '9' {
            return -1;
        }
        total = total * 10 + (c - '0');
    }
    if total > MAX_EPOCH {
        return -1;
    }
    return total;
}

fn epoch_seconds(configured: i64) -> i64 {
    if configured >= 0 {
        return configured;
    }
    // Without a valid override the report uses the wall clock, so two default runs differ
    // only in generated_at. Byte-identical output requires a fixed SOURCE_DATE_EPOCH. The CLI
    // rejects a set-but-empty value before any run, so this fallback only serves direct
    // callers that never went through argument validation.
    var raw: u8[>..] = [];
    if env("SOURCE_DATE_EPOCH", raw) && raw.len > 0 {
        let parsed = parse_epoch(raw[..]);
        if parsed >= 0 {
            return parsed;
        }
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

fn merge_report(collector: Collector&, results: ProviderResult[>..]&, buffers: Buffers&,
    incomplete_run: bool, reason: const u8[:]) -> Report {
    var report = merge(results[..], buffers);
    apply_metadata(collector, report);
    // Coverage was enabled but the run produced no provider record at all. This zero-record
    // document is the last-resort fallback for callers with no target identity: it claims no
    // target (targets stays empty) and no success, only that no identity was available. The
    // CLI records every selected target before finishing, so a CLI run with selected targets
    // never reaches this branch; when a preflight abort reaches it, the caller supplies the
    // deterministic reason and the run_incomplete warning names the run instead.
    if results.len == 0 {
        let code: const u8[:] = if reason.len > 0 {
            "run_incomplete"
        } else {
            "no_provider_data"
        };
        let message: const u8[:] = if reason.len > 0 {
            reason
        } else {
            "coverage produced no provider data"
        };
        push_warning(buffers, code, "", message);
        report.warnings = buffers.warnings;
    }
    // A target skipped by fail-fast (or by a prior fatal target) produced no coverage data.
    // It stays out of targets[] per the per-target rule; the report is marked incomplete
    // instead of pretending the selected set completed.
    report.incomplete = report.incomplete || collector.failure || incomplete_run
        || results.len == 0;
    return report;
}

fn report_failed(collector: Collector&, buffers: Buffers&, results_len: i64, rendered: Error,
    written: bool) -> bool {
    if buffers.error != Error.None {
        warn_failure("report", "coverage merge failed");
    } else if rendered != Error.None {
        warn_failure("report", "cannot render the coverage report");
    } else if !written {
        warn_failure("report", "cannot write the coverage report");
    }
    return collector.failure || results_len == 0 || buffers.error != Error.None
        || rendered != Error.None || !written;
}

fn finish_report(collector: Collector&, test_status: i32, incomplete_run: bool = false,
    reason: const u8[:] = "") -> Completion {
    var completion = Completion {
        status: test_status,
        path: collector.config.output,
    };
    if !collector.config.enabled {
        return completion;
    }
    if collector.published {
        // The document is published at most once per run: a repeated finish returns the
        // real first result instead of re-rendering, re-writing, or reporting zero counts.
        return collector.completion;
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
    var report = merge_report(collector, results, buffers, incomplete_run, reason);
    for warning in report.warnings {
        warn_mapping(warning);
    }
    var bytes: u8[>..] = [];
    let rendered = render(report, bytes);
    var written = false;
    if rendered == Error.None {
        written = publish_report(collector, bytes[..]);
    }
    let failed = report_failed(collector, buffers, results.len, rendered, written);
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
    collector.completion = completion;
    return completion;
}
