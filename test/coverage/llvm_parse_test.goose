// LLVM export parser rejects malformed records without retaining the full export document.
namespace coverage_llvm_parse_test;

import os;

import goosetest;
import src.coverage.llvm_parse;
import test_support.selfhost;

fn test_malformed_export(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let path = str(root, "/malformed.json");
    assert(write_file(path, "{\"data\":[{\"functions\":[{\"name\":\"broken\"}]}]}"));
    var spans: coverage::SymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var buffers = coverage::ParseBuffers {
        spans: spans,
        names: names,
        symbols: symbols,
        warnings: warnings,
        ..
    };
    let result = coverage::parse_export(path, buffers);
    assert(result.error == coverage::ParseError.Malformed);
    assert(result.symbols.len == 0);
}

fn test_export_limit(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let path = str(root, "/large.json");
    assert(write_file(path, "{\"functions\":[]}"));
    var spans: coverage::SymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var buffers = coverage::ParseBuffers {
        limits: coverage::ParseLimits {
            max_export_bytes: 4,
        },
        spans: spans,
        names: names,
        symbols: symbols,
        warnings: warnings,
    };
    let result = coverage::parse_export(path, buffers);
    assert(result.error == coverage::ParseError.ExportLimit);
}
