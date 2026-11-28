// Generated-C scanner extracts project production Goose paths, filters roots, and rejects escapes.
namespace coverage_compiled_files_test;

import std;

import goosetest;
import src.coverage.compiled_files;
import src.coverage.model;

fn declaration(name: u8[:], path: u8[:]) -> u8[>..] {
    return str("static const char gs_file", name, "[] = \"", path, "\";\n");
}

fn joined(files: const u8[:][:]) -> u8[>..] {
    var out: u8[>..] = [];
    for file in files {
        if out.len > 0 {
            out.push('\n');
        }
        out.append(file);
    }
    return out;
}

fn test_extract_gs_files(outer: goosetest::Test&) {
    var text: u8[>..] = [];
    text.append("/* data */\n");
    text.append("static const uint8_t gs_str0[48] = \"static const char gs_file0[] = \\\"src/fake.goose\\\";\";\n");
    text.append(declaration("0", "src/b.goose"));
    text.append(declaration("1", "src/a.goose"));
    text.append(declaration("2", "src/b.goose"));
    text.append(declaration("3", "src/\\x61.goose"));
    text.append(declaration("4", "src/quote\\\"name.goose"));
    text.append(declaration("5", "src/back\\\\slash.goose"));
    let roots: const u8[:][0] = [];
    let input = coverage::CompiledInput {
        project: "/work",
        entry: "goosetest_root.goose",
        test_roots: roots,
    };
    var paths: u8[>..] = [];
    var spans: coverage::CompiledSpan[>..] = [];
    var files: const u8[:][>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var targets: u8[>..] = [];
    var buffers = coverage::CompiledBuffers {
        paths: paths,
        spans: spans,
        files: files,
        warnings: warnings,
        targets: targets,
    };
    assert(coverage::scan_compiled(text, input, buffers) == coverage::CompiledScanError.None);
    assert(buffers.warnings.len == 0);
    assert(joined(buffers.files) ==
        "goosetest_root.goose\nsrc/a.goose\nsrc/b.goose\nsrc/back\\slash.goose\nsrc/quote\"name.goose");
    assert(buffers.files[2] == "src/b.goose");
}

fn test_malformed_entry(outer: goosetest::Test&) {
    var text: u8[>..] = [];
    text.append(declaration("0", "src/valid.goose"));
    text.append(declaration("1", "src/nul\\x00.goose"));
    let roots: const u8[:][0] = [];
    let input = coverage::CompiledInput {
        project: "/work",
        entry: "goosetest_root.goose",
        test_roots: roots,
        target: "core",
    };
    var paths: u8[>..] = [];
    var spans: coverage::CompiledSpan[>..] = [];
    var files: const u8[:][>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var targets: u8[>..] = [];
    var buffers = coverage::CompiledBuffers {
        paths: paths,
        spans: spans,
        files: files,
        warnings: warnings,
        targets: targets,
    };
    assert(coverage::scan_compiled(text, input, buffers) == coverage::CompiledScanError.Malformed);
    assert(buffers.warnings.len == 1);
    assert(buffers.warnings[0].code == "compiled_files_malformed");
    assert(buffers.files.len == 0);
}

fn test_filter_test_roots(outer: goosetest::Test&) {
    var text: u8[>..] = [];
    text.append(declaration("0", "/work/src/absolute.goose"));
    text.append(declaration("1", "src/relative.goose"));
    text.append(declaration("2", "tests/unit_test.goose"));
    text.append(declaration("3", "checks/integration_test.goose"));
    text.append(declaration("4", "goosetest_generated/runner.goose"));
    text.append(declaration("5", "src/test_support/helper.goose"));
    text.append(declaration("6", "native/helper.c"));
    text.append(declaration("7", "/outside/src/outside.goose"));
    text.append(declaration("8", "checks/deeper/more_test.goose"));
    text.append(declaration("9", ".goosetest_runner.goose"));
    let roots: const u8[:][2] = ["tests", "checks"];
    let input = coverage::CompiledInput {
        project: "/work",
        entry: "app.goose",
        test_roots: roots,
        target: "core",
        configured: true,
    };
    var paths: u8[>..] = [];
    var spans: coverage::CompiledSpan[>..] = [];
    var files: const u8[:][>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var targets: u8[>..] = [];
    var buffers = coverage::CompiledBuffers {
        paths: paths,
        spans: spans,
        files: files,
        warnings: warnings,
        targets: targets,
    };
    assert(coverage::scan_compiled(text, input, buffers) == coverage::CompiledScanError.None);
    assert(buffers.warnings.len == 0);
    assert(joined(buffers.files) == "app.goose\nsrc/absolute.goose\nsrc/relative.goose");

    var legacy_text: u8[>..] = [];
    legacy_text.append(declaration("0", "src/keep.goose"));
    legacy_text.append(declaration("1", "test/legacy_test.goose"));
    legacy_text.append(declaration("2", "integration/legacy_test.goose"));
    let legacy_roots: const u8[:][0] = [];
    let legacy = coverage::CompiledInput {
        project: "/work",
        entry: "goosetest_root.goose",
        test_roots: legacy_roots,
    };
    var legacy_paths: u8[>..] = [];
    var legacy_spans: coverage::CompiledSpan[>..] = [];
    var legacy_files: const u8[:][>..] = [];
    var legacy_warnings: coverage::Warning[>..] = [];
    var legacy_targets: u8[>..] = [];
    var legacy_buffers = coverage::CompiledBuffers {
        paths: legacy_paths,
        spans: legacy_spans,
        files: legacy_files,
        warnings: legacy_warnings,
        targets: legacy_targets,
    };
    assert(coverage::scan_compiled(legacy_text, legacy, legacy_buffers) ==
        coverage::CompiledScanError.None);
    assert(joined(legacy_buffers.files) == "goosetest_root.goose\nsrc/keep.goose");
}

fn test_reject_escape(outer: goosetest::Test&) {
    var text: u8[>..] = [];
    text.append(declaration("0", "../outside.goose"));
    text.append(declaration("1", "src/../../outside.goose"));
    text.append(declaration("2", "/outside/src/outside.goose"));
    text.append(declaration("3", "src/../src/keep.goose"));
    text.append(declaration("4", "/work/src/absolute.goose"));
    let roots: const u8[:][0] = [];
    let input = coverage::CompiledInput {
        project: "/work",
        entry: "",
        test_roots: roots,
    };
    var paths: u8[>..] = [];
    var spans: coverage::CompiledSpan[>..] = [];
    var files: const u8[:][>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var targets: u8[>..] = [];
    var buffers = coverage::CompiledBuffers {
        paths: paths,
        spans: spans,
        files: files,
        warnings: warnings,
        targets: targets,
    };
    assert(coverage::scan_compiled(text, input, buffers) == coverage::CompiledScanError.None);
    assert(buffers.warnings.len == 0);
    assert(joined(buffers.files) == "src/absolute.goose\nsrc/keep.goose");
}

fn test_oversize_budget(outer: goosetest::Test&) {
    var text: u8[>..] = [];
    text.append("static const char gs_file0[] = \"src/a.goose\";\n");
    let roots: const u8[:][0] = [];
    let input = coverage::CompiledInput {
        project: "/work",
        entry: "app.goose",
        test_roots: roots,
    };
    var paths: u8[>..] = [];
    var spans: coverage::CompiledSpan[>..] = [];
    var files: const u8[:][>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var targets: u8[>..] = [];
    var buffers = coverage::CompiledBuffers {
        limits: coverage::CompiledLimits {
            max_source_bytes: 4,
        },
        paths: paths,
        spans: spans,
        files: files,
        warnings: warnings,
        targets: targets,
    };
    assert(coverage::scan_compiled(text, input, buffers) == coverage::CompiledScanError.SourceLimit);
    assert(buffers.files.len == 0);
    assert(buffers.warnings.len == 1);
    assert(buffers.warnings[0].code == "compiled_files_oversize");
}
