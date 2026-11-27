// Canonical JSON bytes are exact, escaped text round-trips through an independent parser,
namespace coverage_json_test;

import json;
import os;

import goosetest;
import src.coverage.json;
import src.coverage.model;
import src.platform.coverage_io;
import src.platform.filesystem;
import test_support.filesystem;
import test_support.selfhost;

fn sample_functions() -> coverage::FunctionCoverage[>..] {
    var functions: coverage::FunctionCoverage[>..] = [];
    functions.push(coverage::FunctionCoverage {
            qualified_name: "sample::run",
            line: 7,
            hits: 2,
            covered: true
        });
    return functions;
}

fn golden_file(functions: coverage::FunctionCoverage[>..]&) -> coverage::FileCoverage {
    return coverage::FileCoverage {
        path: "src/sample.goose",
        summary: coverage::summarize(functions),
        functions: functions,
    };
}

fn golden_report(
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

fn first_element(node: json::Node?) -> json::Node? {
    guard node else {
        return null;
    }
    return node.first;
}

fn matches(path: u8[:], expected: u8[:]) -> bool {
    var actual: u8[>..] = [];
    if !read_file(path, actual) {
        return false;
    }
    return actual == expected;
}

fn has_prefix(value: u8[:], prefix: u8[:]) -> bool {
    if value.len < prefix.len {
        return false;
    }
    var index = 0;
    while index < prefix.len {
        if value[index] != prefix[index] {
            return false;
        }
        index += 1;
    }
    return true;
}

fn assert_clean(root: u8[:], name: u8[:]) {
    let project = filesystem::open_project(root);
    assert(project >= 0);
    let directory = filesystem::open_directory(project, name);
    assert(directory > 0);
    var found = false;
    loop {
        var entry: u8[>..] = [];
        let kind = filesystem::next(directory, entry);
        if kind == 0 {
            break;
        }
        assert(kind > 0);
        if has_prefix(entry, ".goose-coverage-") {
            found = true;
        }
    }
    assert(!found);
    assert(filesystem::close_directory(directory) == 0);
    assert(filesystem::close_project(project) == 0);
}

fn test_golden_report(outer: goosetest::Test&) {
    var functions = sample_functions();
    var files: coverage::FileCoverage[>..] = [];
    files.push(golden_file(functions));
    var warnings: coverage::Warning[>..] = [];
    warnings.push(coverage::Warning {
            code: "ambiguous_function",
            target: "core",
            message: "dup::run"
        });
    var targets: coverage::TargetCoverage[>..] = [];
    targets.push(coverage::TargetCoverage {
            name: "core",
            profile: "debug",
            compiler: "clang",
            backend: coverage::Backend.Llvm,
            accuracy: coverage::Accuracy.Exact,
            status: coverage::TargetStatus.Complete,
            files: files,
            summary: coverage::summarize(functions),
        });
    let report = golden_report(files, warnings, targets);
    var output: u8[>..] = [];
    assert(coverage::render(report, output) == coverage::Error.None);
    assert(output == embed_file("../../test_support/fixtures/coverage/golden.json"));

    var doc: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, error = json::parse(output, doc, decoded);
    assert(error.len == 0);
    assert(root != null);
    let version, version_ok = json::as_i64(json::member(root, "schema_version"));
    assert(version_ok);
    assert(version == 1);
    let tool, tool_ok = json::as_string(json::member(root, "tool"));
    assert(tool_ok);
    assert(tool == "goosetest");
    let target = first_element(json::member(root, "targets"));
    let name, name_ok = json::as_string(json::member(target, "name"));
    assert(name_ok);
    assert(name == "core");
    let file = first_element(json::member(target, "files"));
    let entry = first_element(json::member(file, "functions"));
    let hits, hits_ok = json::as_i64(json::member(entry, "hits"));
    assert(hits_ok);
    assert(hits == 2);
    let warning = first_element(json::member(root, "warnings"));
    let code, code_ok = json::as_string(json::member(warning, "code"));
    assert(code_ok);
    assert(code == "ambiguous_function");

    let root_path = selfhost_support::scratch(outer);
    let report_path = str(root_path, "/coverage/goose.json");
    assert(coverage_io::write(root_path, "coverage/goose.json", output) == 0);
    var written: u8[>..] = [];
    assert(read_file(report_path, written));
    assert(written == output);
}

fn test_escaping(outer: goosetest::Test&) {
    let value = "q\"b\\n\n t\t r\r z\0 h\x08 f\x0C e\x1B d\x7F u\xC3\xA9";
    var output: u8[>..] = [];
    coverage::string_into(output, value);
    let expected = str("\"q\\\"b\\\\n\\n t\\t r\\r z\\u0000 h\\b f\\f e\\u001B d\\u007F u",
        "\xC3\xA9\"");
    assert(output == expected);

    var doc: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, error = json::parse(output, doc, decoded);
    assert(error.len == 0);
    assert(root != null);
    let text, ok = json::as_string(root);
    assert(ok);
    assert(text == value);

    var invalid: u8[>..] = [];
    coverage::string_into(invalid, "\xFF");
    assert(invalid == "\"\\u00FF\"");
    var invalid_doc: json::Node[>..] = [];
    var invalid_decoded: u8[>..] = [];
    let invalid_root, invalid_error = json::parse(invalid, invalid_doc, invalid_decoded);
    assert(invalid_error.len == 0);
    assert(invalid_root != null);
}

fn summary_json(covered: i64, functions: i64) -> u8[>..] {
    var files: coverage::FileCoverage[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var targets: coverage::TargetCoverage[>..] = [];
    let report = coverage::Report {
        warnings: warnings,
        summary: coverage::Summary {
            functions: functions,
            covered: covered,
        },
        targets: targets,
        files: files,
    };
    var output: u8[>..] = [];
    assert(coverage::render(report, output) == coverage::Error.None);
    return output;
}

fn test_percent_formatting(outer: goosetest::Test&) {
    let partial = summary_json(2, 3);
    outer.assert_contains("\"percent\":66.66", partial);
    let none = summary_json(0, 0);
    outer.assert_contains("\"percent\":0.00", none);
    let complete = summary_json(3, 3);
    outer.assert_contains("\"percent\":100.00", complete);
}

fn test_atomic_overwrite(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    filesystem_support::write(root, "keep.txt", "keep\n");
    let path = str(root, "/coverage/goose.json");
    assert(coverage_io::write(root, "coverage/goose.json", "first report\n") == 0);
    assert(matches(path, "first report\n"));
    assert(filesystem_support::mode(path) == 420);
    filesystem_support::write(root, "coverage/keep.json", "unrelated\n");
    assert(filesystem_support::chmod(path, 416) == 0);
    assert(coverage_io::write(root, "coverage/goose.json", "second report body\n") == 0);
    assert(matches(path, "second report body\n"));
    assert(filesystem_support::mode(path) == 416);
    assert(matches(str(root, "/coverage/keep.json"), "unrelated\n"));
    assert(matches(str(root, "/keep.txt"), "keep\n"));
    assert_clean(root, "coverage");
}

fn test_reject_symlink_target(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    filesystem_support::write(root, "real.json", "original\n");
    assert(filesystem_support::symlink(str(root, "/real.json"), str(root, "/link.json")) == 0);
    assert(coverage_io::write(root, "link.json", "replacement\n") < 0);
    assert(matches(str(root, "/real.json"), "original\n"));
    assert(matches(str(root, "/link.json"), "original\n"));

    assert(make_dir(str(root, "/real_dir")));
    assert(filesystem_support::symlink(str(root, "/real_dir"), str(root, "/link_dir")) == 0);
    assert(coverage_io::write(root, "link_dir/report.json", "replacement\n") < 0);
    assert(!file_exists(str(root, "/real_dir/report.json")));
}

fn test_output_limit(outer: goosetest::Test&) {
    var files: coverage::FileCoverage[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var targets: coverage::TargetCoverage[>..] = [];
    let report = coverage::Report {
        warnings: warnings,
        targets: targets,
        files: files,
    };
    var output: u8[>..] = [];
    let limits = coverage::Limits {
        max_json_bytes: 4,
    };
    assert(coverage::render(report, output, limits) == coverage::Error.OutputLimit);
    assert(output.len == 0);
}
