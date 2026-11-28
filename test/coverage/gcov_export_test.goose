// Gcov pairing copies one .gcda/.gcno pair per unit, bounds the export, and keeps no partial symbols.
namespace coverage_gcov_export_test;

import os;
import std;

import goosetest;
import src.coverage.gcov;
import src.coverage.gcov_export;
import src.coverage.gcov_parse;
import src.coverage.mapping;
import src.coverage.model;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

fn export_fixture() -> u8[>..] {
    return str("{\"format_version\": \"2\", \"gcc_version\": \"16.2.0\", ",
        "\"current_working_directory\": \"/project\", \"data_file\": \"0.gcno\", ",
        "\"files\": [{\"file\": \"goosetest_generated/build/prog/tests.c\", \"functions\": [",
        "{\"name\": \"sample_called_g6\", \"demangled_name\": \"sample_called_g6\", ",
        "\"start_line\": 2634, \"blocks\": 1, \"blocks_executed\": 1, ",
        "\"execution_count\": 4, \"prime_path_coverage\": []}], ",
        "\"lines\": [{\"line_number\": 2634, \"count\": 4, \"branches\": []}]}]}");
}

fn export_buffers(spans: coverage::GcovSymbolSpan[>..]&, names: u8[>..]&,
    symbols: coverage::SymbolCount[>..]&) -> coverage::GcovParseBuffers {
    return coverage::GcovParseBuffers {
        spans: spans,
        names: names,
        symbols: symbols
    };
}

fn export_limits() -> process::Limits {
    return process::Limits {
        deadline_ms: 5000,
        grace_ms: 100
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

fn export_input(project: const u8[:], pairs: const u8[:],
    tool: const u8[:]) -> coverage::GcovExportInput {
    return coverage::GcovExportInput {
        tool: export_path(tool, ""),
        pairs_dir: export_pairing(project, pairs),
        cache_root: export_path(project, "/cache"),
        object_root: export_path(project, "/objects"),
        export_limits: coverage::GcovExportLimits {
            ..
        }
    };
}

fn export_tool(root: const u8[:], name: const u8[:], text: const u8[:]) -> u8[>..] {
    let path = str(root, "/", name);
    assert(write_file(path, str("#!/bin/sh\nprintf '", text, "\\n'\nexit 0\n")));
    assert(filesystem_support::chmod(path, 493) == 0);
    return path;
}

fn failing_tool(root: const u8[:], name: const u8[:], body: const u8[:]) -> u8[>..] {
    let path = str(root, "/", name);
    assert(write_file(path, str("#!/bin/sh\n", body, "\n")));
    assert(filesystem_support::chmod(path, 493) == 0);
    return path;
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
    let tool = export_tool(root[..], "gcov-16", fixture[..]);
    var storage: u8[>..] = [];
    var profiles: const u8[:][>..] = [];
    assert(coverage::gcov_scan(str(project, "/profiles"), storage, profiles)
        == coverage::GcovScanError.None);
    assert(profiles.len == 2);
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = export_buffers(spans, names, symbols);
    var warnings: coverage::Warning[>..] = [];
    var warn_storage: u8[>..] = [];
    let exported = coverage::gcov_export(export_input(project[..], "/pairs", tool[..]),
        profiles[..], export_limits(), buffers, warnings, warn_storage);
    assert(exported == coverage::GcovExportError.None);
    assert(warnings.len == 1);
    assert(warnings[0].code == "gcov_object_missing");
    assert(warnings[0].target == "extra.gcda");
    assert(buffers.symbols.len == 1);
    assert(buffers.symbols[0].name == "sample_called_g6");
    assert(buffers.symbols[0].hits == 4);
    let pairs = str(project, "/pairs");
    assert(file_exists(str(pairs, "/0.gcda")));
    assert(file_exists(str(pairs, "/0.gcno")));
    assert(!file_exists(str(pairs, "/0.json")));
    assert(!file_exists(str(pairs, "/stale.json")));
    assert(!file_exists(str(pairs, "/1.gcda")));
}

fn test_export_missing_object(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/tests-run.gcda", "profile");
    let tool = export_tool(root[..], "gcov-16", "unused");
    var storage: u8[>..] = [];
    var profiles: const u8[:][>..] = [];
    assert(coverage::gcov_scan(str(project, "/profiles"), storage, profiles)
        == coverage::GcovScanError.None);
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = export_buffers(spans, names, symbols);
    var warnings: coverage::Warning[>..] = [];
    var warn_storage: u8[>..] = [];
    let empty = coverage::gcov_export(export_input(project[..], "/pairs", tool[..]),
        profiles[..], export_limits(), buffers, warnings, warn_storage);
    assert(empty == coverage::GcovExportError.NoObjects);
    assert(warnings.len == 0);
    assert(buffers.symbols.len == 0);
    assert(coverage::gcov_export_text(coverage::GcovExportError.NoObjects)
        == "gcov object files are missing for the collected profiles");

    filesystem_support::write(project, "objects/other.gcno", "object");
    var stale_spans: coverage::GcovSymbolSpan[>..] = [];
    var stale_names: u8[>..] = [];
    var stale_symbols: coverage::SymbolCount[>..] = [];
    var stale_buffers = export_buffers(stale_spans, stale_names, stale_symbols);
    var stale_warnings: coverage::Warning[>..] = [];
    var stale_storage: u8[>..] = [];
    let unmatched = coverage::gcov_export(export_input(project[..], "/pairs", tool[..]),
        profiles[..], export_limits(), stale_buffers, stale_warnings, stale_storage);
    assert(unmatched == coverage::GcovExportError.NoObjects);
    assert(stale_warnings.len == 1);
    assert(stale_warnings[0].code == "gcov_object_missing");
    assert(stale_warnings[0].target == "tests-run.gcda");
    assert(stale_symbols.len == 0);
}

fn test_export_rejections(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/tests-run.gcda", "profile");
    let tool = export_tool(root[..], "gcov-16", "unused");
    var storage: u8[>..] = [];
    var profiles: const u8[:][>..] = [];
    assert(coverage::gcov_scan(str(project, "/profiles"), storage, profiles)
        == coverage::GcovScanError.None);
    var tool_spans: coverage::GcovSymbolSpan[>..] = [];
    var tool_names: u8[>..] = [];
    var tool_symbols: coverage::SymbolCount[>..] = [];
    var tool_buffers = export_buffers(tool_spans, tool_names, tool_symbols);
    var tool_warnings: coverage::Warning[>..] = [];
    var tool_storage: u8[>..] = [];
    let missing_tool = coverage::gcov_export(export_input(project[..], "/pairs", ""[..]),
        profiles[..], export_limits(), tool_buffers, tool_warnings, tool_storage);
    assert(missing_tool == coverage::GcovExportError.MissingTool);
    assert(coverage::gcov_export_text(coverage::GcovExportError.MissingTool)
        == "gcov could not be executed");

    var no_pairs_spans: coverage::GcovSymbolSpan[>..] = [];
    var no_pairs_names: u8[>..] = [];
    var no_pairs_symbols: coverage::SymbolCount[>..] = [];
    var no_pairs_buffers = export_buffers(no_pairs_spans, no_pairs_names, no_pairs_symbols);
    var no_pairs_warnings: coverage::Warning[>..] = [];
    var no_pairs_storage: u8[>..] = [];
    let no_pairs = coverage::gcov_export(export_input(project[..], "", tool[..]),
        profiles[..], export_limits(), no_pairs_buffers, no_pairs_warnings, no_pairs_storage);
    assert(no_pairs == coverage::GcovExportError.CopyFailure);
}

fn test_export_failure(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let project = export_project(root[..]);
    filesystem_support::write(project, "profiles/tests-run.gcda", "profile");
    filesystem_support::write(project, "objects/tests-run.gcno", "object");
    var storage: u8[>..] = [];
    var profiles: const u8[:][>..] = [];
    assert(coverage::gcov_scan(str(project, "/profiles"), storage, profiles)
        == coverage::GcovScanError.None);
    let failing = failing_tool(root[..], "gcov-fails", "exit 3");
    var fail_spans: coverage::GcovSymbolSpan[>..] = [];
    var fail_names: u8[>..] = [];
    var fail_symbols: coverage::SymbolCount[>..] = [];
    var fail_buffers = export_buffers(fail_spans, fail_names, fail_symbols);
    var fail_warnings: coverage::Warning[>..] = [];
    var fail_storage: u8[>..] = [];
    let failed = coverage::gcov_export(export_input(project[..], "/pairs", failing[..]),
        profiles[..], export_limits(), fail_buffers, fail_warnings, fail_storage);
    assert(failed == coverage::GcovExportError.Export);
    assert(fail_symbols.len == 0);

    let garbage = export_tool(root[..], "gcov-garbage", "not json");
    var garbage_spans: coverage::GcovSymbolSpan[>..] = [];
    var garbage_names: u8[>..] = [];
    var garbage_symbols: coverage::SymbolCount[>..] = [];
    var garbage_buffers = export_buffers(garbage_spans, garbage_names, garbage_symbols);
    var garbage_warnings: coverage::Warning[>..] = [];
    var garbage_storage: u8[>..] = [];
    let unparsed = coverage::gcov_export(export_input(project[..], "/pairs", garbage[..]),
        profiles[..], export_limits(), garbage_buffers, garbage_warnings, garbage_storage);
    assert(unparsed == coverage::GcovExportError.Parse);
    assert(garbage_symbols.len == 0);

    let old = export_tool(root[..], "gcov-old", str(
        "{\"format_version\": \"1\", \"files\": [{\"file\": \"a.c\", ",
        "\"functions\": [{\"name\": \"a_g1\", \"execution_count\": 1}]}]}"));
    var old_spans: coverage::GcovSymbolSpan[>..] = [];
    var old_names: u8[>..] = [];
    var old_symbols: coverage::SymbolCount[>..] = [];
    var old_buffers = export_buffers(old_spans, old_names, old_symbols);
    var old_warnings: coverage::Warning[>..] = [];
    var old_storage: u8[>..] = [];
    let stale = coverage::gcov_export(export_input(project[..], "/pairs", old[..]),
        profiles[..], export_limits(), old_buffers, old_warnings, old_storage);
    assert(stale == coverage::GcovExportError.Format);
    assert(old_symbols.len == 0);
    assert(coverage::gcov_export_text(coverage::GcovExportError.Format)
        == "gcov JSON format is unsupported");
}
