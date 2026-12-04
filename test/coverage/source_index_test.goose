// Source index tests cover namespaces, qualifiers, generics, lexical decoys, duplicates, and hard budgets.
namespace coverage_source_index_test;

import std;

import goosetest;
import src.coverage.model;
import src.coverage.source_index;
import src.coverage.source_index_io;
import src.discovery.model;

fn with_index<F>(limits: coverage::SourceIndexLimits = coverage::SourceIndexLimits {
    }) {
    var functions: coverage::SourceFunction[>..] = [];
    var names: u8[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var buffers = coverage::SourceIndexBuffers {
        limits: limits,
        functions: functions,
        names: names,
        warnings: warnings,
    };
    F(buffers);
}

fn joined(buffers: coverage::SourceIndexBuffers&) -> u8[>..] {
    var out: u8[>..] = [];
    for entry in buffers.functions {
        out.append(coverage::source_name(buffers, entry));
        out.push(':');
        out.append(str(entry.line));
        out.push('\n');
    }
    return out;
}

fn joined_keys(buffers: coverage::SourceIndexBuffers&) -> u8[>..] {
    var out: u8[>..] = [];
    for entry in buffers.functions {
        out.append(coverage::source_match_key(buffers, entry));
        out.push('\n');
    }
    return out;
}

fn test_namespace_functions(outer: goosetest::Test&) {
    with_index() {
        buffers =>
        var source: u8[>..] = [];
        source.append("namespace g = demo; namespace alpha; namespace d = demo;\n");
        source.append("import std;\n");
        source.append("fn one() {}\n");
        source.append("fn two(a: i64) -> i64 { return a; }\n");
        source.append("thread_fn worker() {}\n");
        source.append("fn ::main() {}\n");
        source.append("inline fn inline_one() {}\n");
        source.append("checkfree export \"x\" simd recursive fn prefixed() {}\n");
        source.append("extern fn external() = \"external\";\n");
        assert(coverage::scan_source("src/a.goose", source[..], buffers) ==
            coverage::SourceIndexError.None);
        assert(coverage::finish_index(buffers) == coverage::SourceIndexError.None);
        assert(buffers.functions.len == 7);
        assert(joined(buffers) == str(
            "alpha::one:3\nalpha::two:4\nalpha::worker:5\nmain:6\n",
            "alpha::inline_one:7\nalpha::prefixed:8\nalpha::external:9\n"));
        assert(joined_keys(buffers) == str(
            "alpha_one\nalpha_two\nalpha_worker\nmain\n",
            "alpha_inline_one\nalpha_prefixed\nalpha_external\n"));
        assert(!buffers.functions[0].duplicate);
    }
}

fn test_methods_and_generics(outer: goosetest::Test&) {
    with_index() {
        buffers =>
        var source: u8[>..] = [];
        source.append("namespace demo;\n");
        source.append("fn image::brightness(p: Pt) -> f64 { 0.0 }\n");
        source.append("fn span<T>(a: T, b: T) -> T { a }\n");
        source.append("fn render<T>(x: T) {}\n");
        source.append("fn render<T>(x: const T[:]) {}\n");
        assert(coverage::scan_source("src/generic.goose", source[..], buffers) ==
            coverage::SourceIndexError.None);
        assert(coverage::finish_index(buffers) == coverage::SourceIndexError.None);
        assert(buffers.functions.len == 4);
        assert(coverage::source_name(buffers, buffers.functions[0]) == "image::brightness");
        assert(coverage::source_name(buffers, buffers.functions[1]) == "demo::span<T>");
        assert(coverage::source_match_key(buffers, buffers.functions[1]) == "demo_span");
        assert(coverage::source_name(buffers, buffers.functions[2]) == "demo::render<T>");
        assert(coverage::source_match_key(buffers, buffers.functions[2]) == "demo_render");
        assert(buffers.functions[2].duplicate);
        assert(buffers.functions[3].duplicate);
        assert(buffers.warnings.len == 1);
        assert(buffers.warnings[0].code == "source_index_duplicate");
    }
}

fn test_comments_and_strings(outer: goosetest::Test&) {
    with_index() {
        buffers =>
        var source: u8[>..] = [];
        source.append("namespace decoys;\n");
        source.append("// fn comment_only() {}\n");
        source.append("/* fn block_only() { } */\n");
        source.append("let text = \"fn in_string() {}\";\n");
        source.append("// @Disabled(\"skip\")\n");
        source.append("fn real_one() {}\n");
        source.append("fn outer() {\n");
        source.append("    fn nested() {}\n");
        source.append("    let s = \"fn fake() {}\";\n");
        source.append("}\n");
        assert(coverage::scan_source("src/decoys.goose", source[..], buffers) ==
            coverage::SourceIndexError.None);
        assert(coverage::finish_index(buffers) == coverage::SourceIndexError.None);
        assert(buffers.functions.len == 2);
        assert(joined(buffers) == "decoys::real_one:6\ndecoys::outer:7\n");
        assert(buffers.warnings.len == 0);
    }
}

fn test_duplicate_detection(outer: goosetest::Test&) {
    with_index() {
        buffers =>
        assert(coverage::scan_source("src/a.goose",
            "namespace dup;\nfn alpha() {}\nfn beta() {}\n", buffers) ==
            coverage::SourceIndexError.None);
        assert(coverage::scan_source("src/b.goose", "namespace dup;\nfn alpha() {}\n", buffers) ==
            coverage::SourceIndexError.None);
        assert(coverage::scan_source("entry.goose", "fn alpha() {}\n", buffers) ==
            coverage::SourceIndexError.None);
        assert(coverage::finish_index(buffers) == coverage::SourceIndexError.None);
        assert(buffers.functions.len == 4);
        assert(buffers.functions[0].duplicate);
        assert(!buffers.functions[1].duplicate);
        assert(buffers.functions[2].duplicate);
        assert(!buffers.functions[3].duplicate);
        assert(buffers.warnings.len == 1);
        assert(buffers.warnings[0].code == "source_index_ambiguous");
    }
}

fn test_limits(outer: goosetest::Test&) {
    with_index(coverage::SourceIndexLimits {
            max_functions: 1,
            ..
        }) {
        buffers =>
        assert(coverage::scan_source("src/a.goose", "fn one() {}\nfn two() {}\n", buffers) ==
            coverage::SourceIndexError.FunctionLimit);
        assert(buffers.functions.len == 1);
    }
    with_index(coverage::SourceIndexLimits {
            max_name_bytes: 4,
            ..
        }) {
        buffers =>
        assert(coverage::scan_source("src/a.goose", "fn long_name() {}\n", buffers) ==
            coverage::SourceIndexError.NameLimit);
        assert(buffers.functions.len == 0);
    }
    with_index(coverage::SourceIndexLimits {
            max_files: 1,
            ..
        }) {
        buffers =>
        let files: const u8[:][2] = ["src/a.goose", "src/b.goose"];
        assert(coverage::build_index("/missing", files, buffers) == coverage::SourceIndexError.FileLimit);
    }
    with_index(coverage::SourceIndexLimits {
            syntax: discovery::SyntaxLimits {
                max_tokens: 1,
                ..
            },
            ..
        }) {
        buffers =>
        assert(coverage::scan_source("src/a.goose", "fn one() {}\n", buffers) ==
            coverage::SourceIndexError.Syntax);
        assert(buffers.issue == discovery::SyntaxIssue.Tokens);
    }
    with_index(coverage::SourceIndexLimits {
            syntax: discovery::SyntaxLimits {
                max_file_bytes: 4,
                ..
            },
            ..
        }) {
        buffers =>
        assert(coverage::scan_source("src/a.goose", "fn one() {}\n", buffers) ==
            coverage::SourceIndexError.FileBytes);
        assert(buffers.functions.len == 0);
    }
    with_index(coverage::SourceIndexLimits {
            syntax: discovery::SyntaxLimits {
                max_total_bytes: 4,
                ..
            },
            ..
        }) {
        buffers =>
        assert(coverage::scan_source("src/a.goose", "fn one() {}\n", buffers) ==
            coverage::SourceIndexError.TotalBytes);
        assert(buffers.functions.len == 0);
    }
}
