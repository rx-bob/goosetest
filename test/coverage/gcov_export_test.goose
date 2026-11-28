// Gcov pairing copies each .gcda/.gcno pair, bounds the export, and keeps no partial symbols or JSON.
namespace coverage_gcov_export_test;

import os;
import std;

import goosetest;
import src.coverage.gcov;
import src.coverage.gcov_export;
import src.coverage.gcov_parse;
import src.coverage.mapping;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

struct ExportCase {
    project: u8[..4096] = [],
    pairs: u8[..4096] = [],
    tool: u8[..4096] = [],
    source: u8[..4096] = [],
    cache: u8[..4096] = [],
    objects: u8[..4096] = [],
    limits: coverage::GcovExportLimits = coverage::GcovExportLimits {
        ..
    },
}

fn export_fixture() -> u8[>..] {
    return str("{\"format_version\": \"2\", \"gcc_version\": \"16.2.0\", ",
        "\"current_working_directory\": \"/project\", \"data_file\": \"0.gcno\", ",
        "\"files\": [{\"file\": \"goosetest_generated/build/prog/tests.c\", \"functions\": [",
        "{\"name\": \"sample_called_g6\", \"demangled_name\": \"sample_called_g6\", ",
        "\"start_line\": 2634, \"blocks\": 1, \"blocks_executed\": 1, ",
        "\"execution_count\": 4, \"prime_path_coverage\": []}], ",
        "\"lines\": [{\"line_number\": 2634, \"count\": 4, \"branches\": []}]}]}");
}

fn export_limits() -> coverage::GcovExportLimits {
    return coverage::GcovExportLimits {
        ..
    };
}

fn export_project(root: const u8[:]) -> u8[>..] {
    let project = filesystem_support::project(root, "p");
    filesystem_support::directory(project, "profiles");
    filesystem_support::directory(project, "pairs");
    filesystem_support::directory(project, "objects");
    filesystem_support::directory(project, "cache");
    return project;
}

fn export_path(value: const u8[:], suffix: const u8[:]) -> u8[..4096] {
    var path: u8[..4096] = [];
    path.append(value);
    path.append(suffix);
    return path;
}

fn export_pairing(project: const u8[:], suffix: const u8[:]) -> u8[..4096] {
    var path: u8[..4096] = [];
    if suffix.len > 0 {
        path.append(project);
        path.append(suffix);
    }
    return path;
}

fn export_case(project: const u8[:], pairs: const u8[:], tool: const u8[:],
    source: const u8[:], limits: coverage::GcovExportLimits) -> ExportCase {
    var cache = export_path(project, "/cache");
    var objects = export_path(project, "/objects");
    return ExportCase {
        project: export_path(project, ""),
        pairs: export_pairing(project, pairs),
        tool: export_path(tool, ""),
        source: export_path(source, ""),
        cache: cache,
        objects: objects,
        limits: limits
    };
}

fn export_buffers(spans: coverage::GcovSymbolSpan[>..]&, names: u8[>..]&,
    symbols: coverage::SymbolCount[>..]&) -> coverage::GcovParseBuffers {
    return coverage::GcovParseBuffers {
        spans: spans,
        names: names,
        symbols: symbols
    };
}

fn export_tool(root: const u8[:], name: const u8[:], text: const u8[:]) -> u8[>..] {
    let path = str(root, "/", name);
    assert(write_file(path, str("#!/bin/sh\nprintf '", text, "\\n'\nexit 0\n")));
    assert(filesystem_support::chmod(path, 493) == 0);
    return path;
}

fn export_tool_logging(root: const u8[:], name: const u8[:], text: const u8[:],
    log: const u8[:]) -> u8[>..] {
    let path = str(root, "/", name);
    assert(write_file(path, str("#!/bin/sh\nprintf '%s|%s\\n' \"$PWD\" \"$*\" >> ", log,
        "\nprintf '", text, "\\n'\nexit 0\n")));
    assert(filesystem_support::chmod(path, 493) == 0);
    return path;
}

fn failing_tool(root: const u8[:], name: const u8[:], body: const u8[:]) -> u8[>..] {
    let path = str(root, "/", name);
    assert(write_file(path, str("#!/bin/sh\n", body, "\n")));
    assert(filesystem_support::chmod(path, 493) == 0);
    return path;
}

fn export_listing(path: const u8[:]) -> u8[>..] {
    var listing: u8[>..] = [];
    if !list_dir(path, listing) {
        return listing;
    }
    return listing;
}

fn export_probe(scenario: ExportCase, parse: coverage::GcovParseBuffers&,
    warnings: i64&) -> coverage::GcovExportResult {
    var storage: u8[>..] = [];
    var profiles: const u8[:][>..] = [];
    assert(coverage::gcov_scan(str(scenario.project[..], "/profiles"), storage, profiles)
        == coverage::GcovScanError.None);
    var produced: coverage::Warning[>..] = [];
    var warn_storage: u8[>..] = [];
    let result = coverage::gcov_export(coverage::GcovExportInput {
            tool: scenario.tool,
            pairs_dir: scenario.pairs,
            cache_root: scenario.cache,
            object_root: scenario.objects,
            source: scenario.source,
            export_limits: scenario.limits
        }, profiles[..], process::Limits {
            deadline_ms: 5000,
            grace_ms: 100
        }, parse, produced, warn_storage);
    warnings = produced.len;
    return result;
}

fn test_export_pairs(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::directory(project, "profiles/nested");
    filesystem_support::write(project, "profiles/tests-run.gcda", "profile");
    filesystem_support::write(project, "profiles/nested/extra.gcda", "profile");
    filesystem_support::write(project, "objects/tests-run.gcno", "object");
    filesystem_support::write(project, "pairs/stale.json", "stale");
    let fixture = export_fixture();
    let log = str(root, "/gcov.log");
    let tool = export_tool_logging(root[..], "gcov-16", fixture[..], log[..]);
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var parse = export_buffers(spans, names, symbols);
    var warnings: i64 = 0;
    let result = export_probe(export_case(project[..], "/pairs", tool[..], "tests.c"[..],
        export_limits()), parse, warnings);
    assert(result.error == coverage::GcovExportError.None);
    assert(result.message.len == 0);
    assert(warnings == 1);
    assert(symbols.len == 1);
    assert(symbols[0].name == "sample_called_g6");
    assert(symbols[0].hits == 4);
    let pairs = str(project, "/pairs");
    assert(file_exists(str(pairs, "/0.gcda")));
    assert(file_exists(str(pairs, "/0.gcno")));
    let listing = export_listing(pairs[..]);
    assert(find(listing[..], ".json") < 0);
    assert(find(listing[..], ".gz") < 0);
    assert(!file_exists(str(pairs, "/stale.json")));
    assert(!file_exists(str(pairs, "/1.gcda")));
    var text: u8[>..] = [];
    assert(read_file(log[..], text));
    var lines: i64 = 0;
    for byte in text {
        if byte == '\n' {
            lines += 1;
        }
    }
    assert(find(text[..], "-j -t 0.gcno") >= 0);
    assert(find(text[..], "/pairs|") >= 0);
    assert(lines == 1);
}

fn test_export_missing_object(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/tests-run.gcda", "profile");
    let tool = export_tool(root[..], "gcov-16", "unused");
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var parse = export_buffers(spans, names, symbols);
    var warnings: i64 = 0;
    let empty = export_probe(export_case(project[..], "/pairs", tool[..], ""[..],
        export_limits()), parse, warnings);
    assert(empty.error == coverage::GcovExportError.NoObjects);
    assert(warnings == 0);
    assert(symbols.len == 0);
    assert(coverage::gcov_export_text(coverage::GcovExportError.NoObjects)
        == "gcov object files are missing for the collected profiles");

    filesystem_support::write(project, "objects/other.gcno", "object");
    let unmatched = export_probe(export_case(project[..], "/pairs", tool[..], ""[..],
        export_limits()), parse, warnings);
    assert(unmatched.error == coverage::GcovExportError.NoObjects);
    assert(warnings == 1);
    assert(symbols.len == 0);
    let listing = export_listing(str(project, "/pairs")[..]);
    assert(find(listing[..], ".json") < 0);
}

fn test_export_rejections(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/tests-run.gcda", "profile");
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var parse = export_buffers(spans, names, symbols);
    var warnings: i64 = 0;
    let missing_tool = export_probe(export_case(project[..], "/pairs", ""[..], ""[..],
        export_limits()), parse, warnings);
    assert(missing_tool.error == coverage::GcovExportError.MissingTool);
    assert(coverage::gcov_export_text(coverage::GcovExportError.MissingTool)
        == "gcov could not be executed");

    let tool = export_tool(root[..], "gcov-16", "unused");
    let no_pairs = export_probe(export_case(project[..], ""[..], tool[..], ""[..],
        export_limits()), parse, warnings);
    assert(no_pairs.error == coverage::GcovExportError.PairDir);

    filesystem_support::write(project, "profiles/second.gcda", "profile");
    filesystem_support::write(project, "objects/tests-run.gcno", "object");
    filesystem_support::write(project, "objects/second.gcno", "object");
    let fixture = export_fixture();
    let valid = export_tool(root[..], "gcov-valid", fixture[..]);
    var limited = export_limits();
    limited.max_pairs = 1;
    let pair_limit = export_probe(export_case(project[..], "/pairs", valid[..], "tests.c"[..],
        limited), parse, warnings);
    assert(pair_limit.error == coverage::GcovExportError.PairLimit);
    assert(symbols.len == 1);

    var invalid = export_limits();
    invalid.max_pair_bytes = 0;
    let bad_limits = export_probe(export_case(project[..], "/pairs", valid[..], "tests.c"[..],
        invalid), parse, warnings);
    assert(bad_limits.error == coverage::GcovExportError.InvalidLimits);
}

fn test_export_failure(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/tests-run.gcda", "profile");
    filesystem_support::write(project, "objects/tests-run.gcno", "object");
    let pairs = str(project, "/pairs");
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var parse = export_buffers(spans, names, symbols);
    var warnings: i64 = 0;
    let failing = failing_tool(root[..], "gcov-fails", "exit 3");
    let failed = export_probe(export_case(project[..], "/pairs", failing[..], ""[..],
        export_limits()), parse, warnings);
    assert(failed.error == coverage::GcovExportError.Export);
    assert(symbols.len == 0);
    assert(find(export_listing(pairs[..])[..], ".json") < 0);

    let garbage = export_tool(root[..], "gcov-garbage", "not json");
    let unparsed = export_probe(export_case(project[..], "/pairs", garbage[..], ""[..],
        export_limits()), parse, warnings);
    assert(unparsed.error == coverage::GcovExportError.Parse);
    assert(symbols.len == 0);
    assert(find(export_listing(pairs[..])[..], ".json") < 0);

    let old = export_tool(root[..], "gcov-old", str(
        "{\"format_version\": \"1\", \"files\": [{\"file\": \"a.c\", ",
        "\"functions\": [{\"name\": \"a_g1\", \"execution_count\": 1}]}]}"));
    let stale = export_probe(export_case(project[..], "/pairs", old[..], ""[..],
        export_limits()), parse, warnings);
    assert(stale.error == coverage::GcovExportError.Format);
    assert(symbols.len == 0);
    assert(find(export_listing(pairs[..])[..], ".json") < 0);
    assert(coverage::gcov_export_text(coverage::GcovExportError.Format)
        == "gcov JSON format is unsupported");

    let cancelling = failing_tool(root[..], "gcov-cancel", "kill -INT $PPID\nsleep 30");
    let cancelled = export_probe(export_case(project[..], "/pairs", cancelling[..], ""[..],
        export_limits()), parse, warnings);
    assert(cancelled.error == coverage::GcovExportError.Cancelled);
    assert(symbols.len == 0);
    assert(find(export_listing(pairs[..])[..], ".json") < 0);
}

fn export_large_object(project: const u8[:], size: i64) -> bool {
    let path = str(project, "/objects/large.gcno");
    if !write_file(path, "") {
        return false;
    }
    var chunk: u8[>..] = [];
    while chunk.len < 65536 {
        chunk.push('x');
    }
    var written: i64 = 0;
    while written < size {
        if !append_file(path, chunk[..]) {
            return false;
        }
        written += chunk.len;
    }
    return true;
}

fn test_export_large_object(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/large.gcda", "profile");
    assert(export_large_object(project[..], 5242880));
    let fixture = export_fixture();
    let tool = export_tool(root[..], "gcov-16", fixture[..]);
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var parse = export_buffers(spans, names, symbols);
    var warnings: i64 = 0;
    let copied = export_probe(export_case(project[..], "/pairs", tool[..], "tests.c"[..],
        export_limits()), parse, warnings);
    assert(copied.error == coverage::GcovExportError.None);
    assert(symbols.len == 1);
    assert(symbols[0].hits == 4);

    var capped = export_limits();
    capped.max_pair_bytes = 4096;
    var capped_spans: coverage::GcovSymbolSpan[>..] = [];
    var capped_names: u8[>..] = [];
    var capped_symbols: coverage::SymbolCount[>..] = [];
    var capped_parse = export_buffers(capped_spans, capped_names, capped_symbols);
    var capped_warnings: i64 = 0;
    let refused = export_probe(export_case(project[..], "/pairs", tool[..], "tests.c"[..], capped),
        capped_parse, capped_warnings);
    assert(refused.error == coverage::GcovExportError.PairSize);
    assert(refused.message.len > 0);
    assert(find(refused.message[..], "large.gcno") >= 0);
    assert(find(refused.message[..], "4096") >= 0);
    assert(capped_symbols.len == 0);
    assert(find(export_listing(str(project, "/pairs")[..])[..], ".json") < 0);
}

fn test_export_partial(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/first.gcda", "profile");
    filesystem_support::write(project, "profiles/second.gcda", "profile");
    filesystem_support::write(project, "objects/first.gcno", "object");
    filesystem_support::write(project, "objects/second.gcno", "object");
    let fixture = export_fixture();
    let mixed = failing_tool(root[..], "gcov-mixed", str(
        "case \"$3\" in 0.gcno) printf '", fixture[..],
        "\\n';; *) printf 'not json\\n';; esac\nexit 0"));
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var parse = export_buffers(spans, names, symbols);
    var warnings: i64 = 0;
    let result = export_probe(export_case(project[..], "/pairs", mixed[..], "tests.c"[..],
        export_limits()), parse, warnings);
    assert(result.error == coverage::GcovExportError.Parse);
    assert(symbols.len == 0);
    assert(find(export_listing(str(project, "/pairs")[..])[..], ".json") < 0);
}

fn test_export_deadline(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/first.gcda", "profile");
    filesystem_support::write(project, "profiles/second.gcda", "profile");
    filesystem_support::write(project, "objects/first.gcno", "object");
    filesystem_support::write(project, "objects/second.gcno", "object");
    let fixture = export_fixture();
    let slow = failing_tool(root[..], "gcov-slow", str(
        "sleep 5\nprintf '", fixture[..], "\\n'\nexit 0"));
    var limited = export_limits();
    limited.max_export_ms = 30;
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var parse = export_buffers(spans, names, symbols);
    var warnings: i64 = 0;
    let started = clock_ns();
    let result = export_probe(export_case(project[..], "/pairs", slow[..], "tests.c"[..], limited),
        parse, warnings);
    let elapsed_ms = (clock_ns() - started) / 1000000;
    assert(result.error == coverage::GcovExportError.Deadline);
    assert(elapsed_ms < 3000);
    assert(coverage::gcov_export_text(coverage::GcovExportError.Deadline)
        == "gcov export exceeded the time limit");
    assert(find(export_listing(str(project, "/pairs")[..])[..], ".json") < 0);
}
