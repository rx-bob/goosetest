// Gcov JSON parsing streams only translation unit functions, rejects unknown formats, and stays bounded.
namespace coverage_gcov_parse_test;

import os;

import goosetest;
import src.coverage.gcov_parse;
import src.coverage.mapping;
import test_support.selfhost;

fn gcov_fixture() -> u8[>..] {
    var text: u8[>..] = [];
    text.append("{\"format_version\": \"2\", \"gcc_version\": \"16.2.0\", ");
    text.append("\"current_working_directory\": \"/project\", \"data_file\": \"tests.gcno\", ");
    text.append("\"files\": [");
    text.append("{\"file\": \"goosetest_generated/build/prog/tests.c\", \"functions\": [");
    text.append("{\"name\": \"sample_called_g6\", \"demangled_name\": \"sample_called_g6\", ");
    text.append("\"start_line\": 2634, \"start_column\": 16, \"end_line\": 2637, ");
    text.append("\"end_column\": 2, \"blocks\": 1, \"blocks_executed\": 1, ");
    text.append("\"execution_count\": 3, \"total_prime_paths\": 0, ");
    text.append("\"covered_prime_paths\": 0, \"prime_path_coverage\": []}, ");
    text.append("{\"name\": \"sample_uncalled_g1\", \"demangled_name\": \"sample_uncalled_g1\", ");
    text.append("\"start_line\": 2641, \"start_column\": 16, \"end_line\": 2644, ");
    text.append("\"end_column\": 2, \"blocks\": 2, \"blocks_executed\": 0, ");
    text.append("\"execution_count\": 0, \"total_prime_paths\": 0, ");
    text.append("\"covered_prime_paths\": 0, \"prime_path_coverage\": []}");
    text.append("], \"lines\": [{\"line_number\": 2634, ");
    text.append("\"function_name\": \"sample_called_g6\", \"count\": 3, ");
    text.append("\"unexecuted_block\": false, \"block_ids\": [2], ");
    text.append("\"branches\": [], \"calls\": [], \"conditions\": []}]}, ");
    text.append("{\"file\": \"/Library/SDK/usr/include/math.h\", \"functions\": [");
    text.append("{\"name\": \"header_inline_g1\", \"execution_count\": 9}], \"lines\": []}]}");
    return text;
}

fn fixture_buffers(spans: coverage::GcovSymbolSpan[>..]&, names: u8[>..]&,
    symbols: coverage::SymbolCount[>..]&,
    limits: coverage::GcovParseLimits) -> coverage::GcovParseBuffers {
    return coverage::GcovParseBuffers {
        limits: limits,
        spans: spans,
        names: names,
        symbols: symbols
    };
}

fn fixture_path(root: const u8[:], text: const u8[:]) -> u8[>..] {
    let path = str(root, "/fixture.json");
    assert(write_file(path, str(text)));
    return path;
}

fn test_parse_function_records(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let fixture = gcov_fixture();
    let path = fixture_path(root[..], fixture[..]);
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = fixture_buffers(spans, names, symbols, coverage::GcovParseLimits {
            ..
        });
    let parsed = coverage::parse_gcov(path[..], buffers);
    assert(parsed.error == coverage::GcovParseError.None);
    assert(parsed.symbols.len == 2);
    assert(parsed.symbols[0].name == "sample_called_g6");
    assert(parsed.symbols[0].hits == 3);
    assert(parsed.symbols[1].name == "sample_uncalled_g1");
    assert(parsed.symbols[1].hits == 0);
    for symbol in parsed.symbols {
        assert(symbol.name != "header_inline_g1");
    }
    assert(coverage::gcov_parse_text(coverage::GcovParseError.None) == "");
    assert(coverage::gcov_parse_text(coverage::GcovParseError.Format)
        == "gcov JSON format is unsupported");
}

fn test_old_format(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let old = fixture_path(root[..], str(
        "{\"format_version\": \"1\", \"gcc_version\": \"8.5.0\", ",
        "\"files\": [{\"file\": \"a.c\", \"functions\": ",
        "[{\"name\": \"a_g1\", \"execution_count\": 1}]}]}"));
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = fixture_buffers(spans, names, symbols, coverage::GcovParseLimits {
            ..
        });
    let parsed = coverage::parse_gcov(old[..], buffers);
    assert(parsed.error == coverage::GcovParseError.Format);
    assert(parsed.symbols.len == 0);

    let absent = fixture_path(root[..], "{\"gcc_version\": \"16.2.0\", \"files\": []}");
    var absent_spans: coverage::GcovSymbolSpan[>..] = [];
    var absent_names: u8[>..] = [];
    var absent_symbols: coverage::SymbolCount[>..] = [];
    var absent_buffers = fixture_buffers(absent_spans, absent_names, absent_symbols,
        coverage::GcovParseLimits {
            ..
        });
    let missing = coverage::parse_gcov(absent[..], absent_buffers);
    assert(missing.error == coverage::GcovParseError.Format);
    assert(missing.symbols.len == 0);
}

fn test_malformed_json(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let fixture = gcov_fixture();
    let truncated = fixture_path(root[..], fixture[0..200]);
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = fixture_buffers(spans, names, symbols, coverage::GcovParseLimits {
            ..
        });
    let parsed = coverage::parse_gcov(truncated[..], buffers);
    assert(parsed.error == coverage::GcovParseError.Malformed);
    assert(parsed.symbols.len == 0);

    let text = fixture_path(root[..], "gcov: cannot open data file");
    var text_spans: coverage::GcovSymbolSpan[>..] = [];
    var text_names: u8[>..] = [];
    var text_symbols: coverage::SymbolCount[>..] = [];
    var text_buffers = fixture_buffers(text_spans, text_names, text_symbols,
        coverage::GcovParseLimits {
            ..
        });
    let malformed = coverage::parse_gcov(text[..], text_buffers);
    assert(malformed.error == coverage::GcovParseError.Malformed);
    assert(malformed.symbols.len == 0);

    let bad_count = fixture_path(root[..], str(
        "{\"format_version\": \"2\", \"files\": [{\"file\": \"a.c\", ",
        "\"functions\": [{\"name\": \"a_g1\", ",
        "\"execution_count\": \"many\"}]}]}"));
    var count_spans: coverage::GcovSymbolSpan[>..] = [];
    var count_names: u8[>..] = [];
    var count_symbols: coverage::SymbolCount[>..] = [];
    var count_buffers = fixture_buffers(count_spans, count_names, count_symbols,
        coverage::GcovParseLimits {
            ..
        });
    let counted = coverage::parse_gcov(bad_count[..], count_buffers);
    assert(counted.error == coverage::GcovParseError.Malformed);
    assert(counted.symbols.len == 0);

    let unterminated = fixture_path(root[..], str(
        "{\"format_version\": \"2\", \"files\": [{\"file\": \"a.c\", ",
        "\"functions\": [{\"name\": \"a_g1\", \"execution_count\": 1}]}]"));
    var cut_spans: coverage::GcovSymbolSpan[>..] = [];
    var cut_names: u8[>..] = [];
    var cut_symbols: coverage::SymbolCount[>..] = [];
    var cut_buffers = fixture_buffers(cut_spans, cut_names, cut_symbols,
        coverage::GcovParseLimits {
            ..
        });
    let cut = coverage::parse_gcov(unterminated[..], cut_buffers);
    assert(cut.error == coverage::GcovParseError.Malformed);
    assert(cut.symbols.len == 0);
}

fn test_parse_limits(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let fixture = gcov_fixture();
    let path = fixture_path(root[..], fixture[..]);

    var byte_spans: coverage::GcovSymbolSpan[>..] = [];
    var byte_names: u8[>..] = [];
    var byte_symbols: coverage::SymbolCount[>..] = [];
    var byte_buffers = fixture_buffers(byte_spans, byte_names, byte_symbols,
        coverage::GcovParseLimits {
            max_json_bytes: 32,
            ..
        });
    assert(coverage::parse_gcov(path[..], byte_buffers).error
        == coverage::GcovParseError.JsonLimit);
    assert(byte_symbols.len == 0);

    var name_spans: coverage::GcovSymbolSpan[>..] = [];
    var name_names: u8[>..] = [];
    var name_symbols: coverage::SymbolCount[>..] = [];
    var name_buffers = fixture_buffers(name_spans, name_names, name_symbols,
        coverage::GcovParseLimits {
            max_name_bytes: 4,
            ..
        });
    assert(coverage::parse_gcov(path[..], name_buffers).error
        == coverage::GcovParseError.NameLimit);
    assert(name_symbols.len == 0);

    var storage_spans: coverage::GcovSymbolSpan[>..] = [];
    var storage_names: u8[>..] = [];
    var storage_symbols: coverage::SymbolCount[>..] = [];
    var storage_buffers = fixture_buffers(storage_spans, storage_names, storage_symbols,
        coverage::GcovParseLimits {
            max_name_bytes: 32,
            max_name_storage_bytes: 32,
            ..
        });
    assert(coverage::parse_gcov(path[..], storage_buffers).error
        == coverage::GcovParseError.StorageLimit);
    assert(storage_symbols.len == 0);
}

fn test_parse_record_limits(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let fixture = gcov_fixture();
    let path = fixture_path(root[..], fixture[..]);
    var symbol_spans: coverage::GcovSymbolSpan[>..] = [];
    var symbol_names: u8[>..] = [];
    var symbol_symbols: coverage::SymbolCount[>..] = [];
    var symbol_buffers = fixture_buffers(symbol_spans, symbol_names, symbol_symbols,
        coverage::GcovParseLimits {
            max_symbols: 1,
            ..
        });
    assert(coverage::parse_gcov(path[..], symbol_buffers).error
        == coverage::GcovParseError.SymbolLimit);
    assert(symbol_symbols.len == 0);

    var file_spans: coverage::GcovSymbolSpan[>..] = [];
    var file_names: u8[>..] = [];
    var file_symbols: coverage::SymbolCount[>..] = [];
    var file_buffers = fixture_buffers(file_spans, file_names, file_symbols,
        coverage::GcovParseLimits {
            max_files: 1,
            ..
        });
    assert(coverage::parse_gcov(path[..], file_buffers).error
        == coverage::GcovParseError.FileLimit);

    var invalid_spans: coverage::GcovSymbolSpan[>..] = [];
    var invalid_names: u8[>..] = [];
    var invalid_symbols: coverage::SymbolCount[>..] = [];
    var invalid_buffers = fixture_buffers(invalid_spans, invalid_names, invalid_symbols,
        coverage::GcovParseLimits {
            chunk_bytes: 0,
            ..
        });
    assert(coverage::parse_gcov(path[..], invalid_buffers).error
        == coverage::GcovParseError.InvalidLimits);

    var absent_spans: coverage::GcovSymbolSpan[>..] = [];
    var absent_names: u8[>..] = [];
    var absent_symbols: coverage::SymbolCount[>..] = [];
    var absent_buffers = fixture_buffers(absent_spans, absent_names, absent_symbols,
        coverage::GcovParseLimits {
            ..
        });
    assert(coverage::parse_gcov(str(root, "/absent.json")[..], absent_buffers).error
        == coverage::GcovParseError.Open);
}
