// Structural cost guarantees: one build and one execution per target, no provider work or
// wrapper environment when coverage is disabled, one source-index pass over compiled files,
// bounded provider parsing, and a single final report write after the target loop.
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
import test_support.coverage_performance;
import test_support.filesystem;
import test_support.selfhost;

// One target means exactly one build and one test execution. Any second launch of either
// tool appends another log line and fails the exact counts below.
fn test_single_build_and_run(outer: goosetest::Test&) {
    let root = scenario(outer, "single");
    let project = str(root, "/project");
    let log = prepare_tools(root[..]);
    prepare_project(project[..]);
    prepare_generated(project[..]);
    prepare_coverage(project[..]);
    let result = pipeline(project[..], root[..], true);
    assert(result.status == 0);
    assert(result.continue_allowed);
    // The pipeline finished collect successfully: one target record with real hits, no
    // failure. Counts below prove the build/run/provider work happened exactly once.
    assert(result.targets == 1);
    assert(result.target_status == coverage::TargetStatus.Complete);
    assert(!result.failed);
    assert(result.hits == 1);
    var calls: u8[>..] = [];
    assert(read_file(log[..], calls));
    assert(count_lines(calls[..], "build ", false) == 1);
    assert(count_lines(calls[..], "run", true) == 1);
    assert(count_lines(calls[..], "coverage_cc=1", true) == 1);
    assert(count_lines(calls[..], "profdata ", false) == 1);
    assert(count_lines(calls[..], "cov ", false) == 1);
    assert(count_lines(calls[..], "gcov ", false) == 0);
    assert(count_text(calls[..], "--cc ") == 1);
}

// Disabled coverage must not add --cc, must not create the wrapper environment, and must
// not invoke any provider tool even when a prepared plan with live tool paths is offered.
fn test_disabled_path_no_provider_calls(outer: goosetest::Test&) {
    let root = scenario(outer, "disabled");
    let project = str(root, "/project");
    let log = prepare_tools(root[..]);
    prepare_project(project[..]);
    let result = pipeline(project[..], root[..], false);
    assert(result.status == 0);
    // Disabled coverage records nothing: no target, no hits, no failure flag.
    assert(result.targets == 0);
    assert(result.hits == 0);
    assert(!result.failed);
    var calls: u8[>..] = [];
    assert(read_file(log[..], calls));
    assert(count_lines(calls[..], "build ", false) == 1);
    assert(count_lines(calls[..], "run", true) == 1);
    assert(count_lines(calls[..], "coverage_cc=", true) == 1);
    assert(count_lines(calls[..], "profdata ", false) == 0);
    assert(count_lines(calls[..], "cov ", false) == 0);
    assert(count_lines(calls[..], "gcov ", false) == 0);
    assert(count_text(calls[..], "--cc") == 0);
    assert(!file_exists(str(project, "/coverage/goose.json")));
    var coverage_root: u8[>..] = [];
    assert(!list_dir(str(project, "/goosetest_generated/coverage"), coverage_root));
}

// The index reads only the compiled file set, once each: a per-file budget admits every
// compiled file exactly once, and a duplicate entry is detected by the same accounting.
fn test_source_index_single_pass(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let project = filesystem_support::project(scratch, "index");
    let a = "namespace a;\nfn alpha() -> i64 { return 1; }\n";
    let b = "namespace b;\nfn beta() -> i64 { return 2; }\nfn gamma() -> i64 { return 3; }\n";
    filesystem_support::write(project, "src/a.goose", a);
    filesystem_support::write(project, "src/b.goose", b);
    var huge: u8[>..] = [];
    huge.append("namespace huge;\n");
    for index in 0..20 {
        huge.append(str("fn huge_only_", index, "() -> i64 { return ", index, "; }\n"));
    }
    filesystem_support::write(project, "src/huge.goose", huge[..]);
    filesystem_support::write(project, "test/other_test.goose",
        "namespace other_test;\nfn test_other(t: goosetest::Test&) { t.assert_true(true); }\n");
    let file_budget = if a.len > b.len {
        a.len
    } else {
        b.len
    };
    var functions: coverage::SourceFunction[>..] = [];
    var names: u8[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var buffers = coverage::SourceIndexBuffers {
        limits: coverage::SourceIndexLimits {
            syntax: discovery::SyntaxLimits {
                max_file_bytes: file_budget,
                max_total_bytes: a.len + b.len,
                ..
            },
            ..
        },
        functions: functions,
        names: names,
        warnings: warnings,
    };
    let compiled: const u8[:][2] = ["src/a.goose", "src/b.goose"];
    assert(coverage::build_index(project[..], compiled[..], buffers) == coverage::SourceIndexError.None);
    assert(buffers.scanned_bytes == a.len + b.len);
    assert(buffers.functions.len == 3);
    assert(coverage::source_name(buffers, buffers.functions[0]) == "a::alpha");
    assert(coverage::source_name(buffers, buffers.functions[1]) == "b::beta");
    assert(coverage::source_name(buffers, buffers.functions[2]) == "b::gamma");
    var index = 0;
    while index < buffers.functions.len {
        assert(buffers.functions[index].file != "src/huge.goose");
        index += 1;
    }
    var repeated_functions: coverage::SourceFunction[>..] = [];
    var repeated_names: u8[>..] = [];
    var repeated_warnings: coverage::Warning[>..] = [];
    var repeated = coverage::SourceIndexBuffers {
        limits: coverage::SourceIndexLimits {
            syntax: discovery::SyntaxLimits {
                max_file_bytes: file_budget,
                max_total_bytes: a.len + b.len,
                ..
            },
            ..
        },
        functions: repeated_functions,
        names: repeated_names,
        warnings: repeated_warnings,
    };
    let duplicated: const u8[:][3] = ["src/a.goose", "src/b.goose", "src/b.goose"];
    assert(coverage::build_index(project[..], duplicated[..], repeated)
        == coverage::SourceIndexError.TotalBytes);
    assert(single_source_call("build_index(project, compiled.files"));
}

// The index call appears in exactly one source location, so the single-pass test cannot pass
// by duplicating the call site instead of the scan.
fn single_source_call(needle: const u8[:]) -> bool {
    var callers: i64 = 0;
    return scan_sources(needle, callers) && callers == 1;
}

// The publication boundary writes once: after a successful finish the collector is marked
// published and holds the real first completion. Removing the report and finishing again
// must not recreate it, so this fails on a second write rather than only a second call site.
// Only one production call site writes the report, and the CLI calls finish once after the
// target loop; those structural scans stay as a second line of defense.
fn test_report_written_once(outer: goosetest::Test&) {
    var total: i64 = 0;
    assert(scan_sources("coverage_io::write(", total));
    assert(total == 1);
    var publication: u8[>..] = [];
    assert(read_file("src/coverage/performance.goose", publication));
    assert(count_text(publication[..], "coverage_io::write(") == 1);
    var runner_text: u8[>..] = [];
    assert(read_file("src/coverage/runner.goose", runner_text));
    assert(count_text(runner_text[..], "publish_report(") == 1);
    var cli: u8[>..] = [];
    assert(read_file("src/cli.goose", cli));
    // Two call sites: the preflight abort writes the incomplete document, and the target
    // loop finishes exactly once afterwards.
    assert(count_text(cli[..], "coverage::finish_report(") == 2);
    let loop_at = find(cli[..], "run_selected_targets(options");
    assert(loop_at >= 0);
    assert(find(cli[loop_at..], "coverage::finish_report(") >= 0);
    let scratch = selfhost::scratch(outer);
    let project = filesystem_support::project(scratch, "report");
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            project: project[..],
            output: "coverage/goose.json",
            profile: "debug",
        }, arena, hits, files, targets);
    add_target(collector, "core", "core.goose");
    add_target(collector, "extra", "extra.goose");
    let completion = coverage::finish_report(collector, 0);
    assert(completion.written);
    assert(completion.functions == 2);
    assert(collector.published);
    var listing: u8[>..] = [];
    assert(list_dir(str(project[..], "/coverage"), listing));
    assert(listing == "goose.json\n");
    var report: u8[>..] = [];
    assert(read_file(str(project[..], "/coverage/goose.json"), report));
    assert(count_text(report[..], "\"name\":\"core\"") == 1);
    assert(count_text(report[..], "\"name\":\"extra\"") == 1);
    // A second finish returns the stored first completion, not zero counts, and publishes
    // nothing: with the document removed it must stay absent.
    assert(delete_file(str(project[..], "/coverage/goose.json")));
    let repeated = coverage::finish_report(collector, 0);
    assert(repeated.written);
    assert(repeated.status == 0);
    assert(repeated.functions == 2);
    assert(repeated.covered == completion.covered);
    assert(repeated.path == completion.path);
    assert(!file_exists(str(project[..], "/coverage/goose.json")));
}

// A stage failure after coverage::prepare keeps the prepared toolchain in the record and a
// deterministic cause, instead of the generic pre-coverage text with an empty identity. The
// workspace cache path is blocked by a regular file, so creation fails after the plan is ready.
fn test_cache_failure_records_cause(outer: goosetest::Test&) {
    let root = scenario(outer, "cache-failure");
    let project = str(root, "/project");
    prepare_project(project);
    var workspace: u8[>..] = [];
    let fd = staging::workspace(project, "", workspace);
    assert(fd >= 0);
    assert(filesystem::close_project(fd) == 0);
    assert(make_dir(str(workspace, "/goose_home")));
    assert(make_dir(str(workspace, "/goose_home/default")));
    assert(write_file(str(workspace, "/goose_home/default/debug-coverage"), "blocked"));
    let outcome = pipeline(project, root, true);
    assert(outcome.status == 2);
    assert(outcome.targets == 1);
    assert(outcome.failed);
    assert(outcome.target_status == coverage::TargetStatus.Failed);
    assert(outcome.target_error[..] == "cannot create the workspace cache directories");
    assert(outcome.target_compiler[..] == "/usr/bin/clang");
    assert(outcome.target_backend == coverage::Backend.Llvm);
}

// A failed write must leave the collector unpublished so a retry can publish: this fails if
// published is recorded before the write, or if the failed completion zeroes the counts.
fn test_failed_write_retries(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let project = filesystem_support::project(scratch, "retry");
    assert(write_file(str(project[..], "/coverage"), "blocked"));
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            project: project[..],
            output: "coverage/goose.json",
            profile: "debug",
        }, arena, hits, files, targets);
    add_target(collector, "core", "core.goose");
    let blocked = coverage::finish_report(collector, 0);
    assert(!blocked.written);
    assert(!collector.published);
    assert(blocked.functions == 1);
    assert(blocked.covered == 1);
    assert(blocked.status == 0);
    assert(!file_exists(str(project[..], "/coverage/goose.json")));
    assert(delete_file(str(project[..], "/coverage")));
    let retried = coverage::finish_report(collector, 0);
    assert(retried.written);
    assert(collector.published);
    assert(retried.functions == 1);
    assert(retried.covered == 1);
    assert(retried.status == 0);
    var report: u8[>..] = [];
    assert(read_file(str(project[..], "/coverage/goose.json"), report));
    assert(count_text(report[..], "\"name\":\"core\"") == 1);
    // The successful retry is the first publication, so a further finish is a no-op.
    assert(delete_file(str(project[..], "/coverage/goose.json")));
    let repeated = coverage::finish_report(collector, 0);
    assert(repeated.written);
    assert(repeated.covered == retried.covered);
    assert(!file_exists(str(project[..], "/coverage/goose.json")));
}

fn add_target(collector: coverage::Collector&, target: const u8[:], entry: const u8[:]) {
    let entries: const u8[:][1] = [entry];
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
            status: coverage::TargetStatus.Complete,
            error: "",
            files: entries,
            functions: functions,
        });
}

// Walk the shipping sources so a new call site for a bounded resource fails these tests:
// the report writer and the source-index builder each have exactly one production caller.
fn scan_sources(needle: const u8[:], total: i64&) -> bool {
    var pending: u8[>..] = [];
    pending.append("src\n");
    var at = 0;
    while at < pending.len {
        var end = at;
        while end < pending.len && pending[end] != '\n' {
            end += 1;
        }
        var directory: u8[>..] = [];
        directory.append(pending[at..end]);
        at = end + 1;
        var listing: u8[>..] = [];
        if !list_dir(directory[..], listing) {
            return false;
        }
        var start = 0;
        for index in 0..listing.len + 1 {
            if index < listing.len && listing[index] != '\n' {
                continue;
            }
            let name = listing[start..index];
            start = index + 1;
            if name.len == 0 {
                continue;
            }
            let path = str(directory[..], "/", name);
            if file_exists(path) {
                if name.len > 6 && name[name.len - 6..] == ".goose" {
                    var text: u8[>..] = [];
                    assert(read_file(path, text));
                    total += count_text(text[..], needle);
                }
                continue;
            }
            pending.append(path);
            pending.push('\n');
        }
    }
    return true;
}

// Oversized provider documents are rejected from the stream before their symbols are
// retained, and the symbol budget bounds what the parser keeps.
fn test_oversized_provider_document(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let oversized = str(scratch, "/oversized.json");
    var document: u8[>..] = [];
    document.append("{\"data\":[{\"functions\":[{\"name\":\"");
    for index in 0..600 {
        document.push('a');
    }
    document.append("_g\",\"count\":1}]}]}");
    assert(write_file(oversized, document[..]));
    var spans: coverage::SymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var buffers = coverage::ParseBuffers {
        limits: coverage::ParseLimits {
            max_export_bytes: 32,
            chunk_bytes: 64,
        },
        spans: spans,
        names: names,
        symbols: symbols,
        warnings: warnings,
    };
    let result = coverage::parse_export(oversized[..], buffers);
    assert(result.error == coverage::ParseError.ExportLimit);
    assert(result.symbols.len == 0);
    assert(buffers.spans.len == 0);
    let crowded = str(scratch, "/crowded.json");
    assert(write_file(crowded, str(
        "{\"data\":[{\"functions\":[{\"name\":\"a_g\",\"count\":1},{\"name\":\"b_g\",\"count\":2},",
        "{\"name\":\"c_g\",\"count\":3}]}]}")));
    var crowded_spans: coverage::SymbolSpan[>..] = [];
    var crowded_names: u8[>..] = [];
    var crowded_symbols: coverage::SymbolCount[>..] = [];
    var crowded_warnings: coverage::Warning[>..] = [];
    var crowded_buffers = coverage::ParseBuffers {
        limits: coverage::ParseLimits {
            max_symbols: 1,
        },
        spans: crowded_spans,
        names: crowded_names,
        symbols: crowded_symbols,
        warnings: crowded_warnings,
    };
    let crowded_result = coverage::parse_export(crowded[..], crowded_buffers);
    assert(crowded_result.error == coverage::ParseError.SymbolLimit);
    assert(crowded_result.symbols.len == 0);
    assert(crowded_buffers.spans.len == 1);
}
