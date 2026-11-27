// Coverage mapping tests cover exact names, prefixes, methods, ambiguity, exclusions, and scale.
namespace coverage_mapping_test;

import std;

import goosetest;
import src.coverage.mapping;
import src.coverage.model;
import src.coverage.source_index;
import src.coverage.source_index_io;

fn with_mapping<F>(
    sources: const u8[:][:],
    symbols: const coverage::SymbolCount[:],
    limits: coverage::MappingLimits = coverage::MappingLimits {
        ..
    },
) {
    let paths: const u8[:][4] = ["src/a.goose", "src/b.goose", "src/c.goose", "src/d.goose"];
    var functions: coverage::SourceFunction[>..] = [];
    var names: u8[>..] = [];
    var source_warnings: coverage::Warning[>..] = [];
    var index = coverage::SourceIndexBuffers {
        functions: functions,
        names: names,
        warnings: source_warnings,
    };
    var at = 0;
    while at < sources.len {
        assert(at < paths.len);
        assert(coverage::scan_source(paths[at], sources[at], index) ==
            coverage::SourceIndexError.None);
        at += 1;
    }
    assert(coverage::finish_index(index) == coverage::SourceIndexError.None);
    var mapped: coverage::FunctionCoverage[>..] = [];
    var mapped_files: const u8[:][>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var buffers = coverage::MappingBuffers {
        limits: limits,
        functions: mapped,
        files: mapped_files,
        warnings: warnings,
    };
    let result = coverage::map(symbols, index, buffers);
    F(result);
}

fn hits_of(result: coverage::MappingResult, name: const u8[:]) -> i64 {
    for entry in result.functions {
        if entry.qualified_name == name {
            return entry.hits;
        }
    }
    return -1;
}

fn line_of(result: coverage::MappingResult, name: const u8[:]) -> i64 {
    for entry in result.functions {
        if entry.qualified_name == name {
            return entry.line;
        }
    }
    return -1;
}

fn covered_of(result: coverage::MappingResult, name: const u8[:]) -> bool {
    for entry in result.functions {
        if entry.qualified_name == name {
            return entry.covered;
        }
    }
    return false;
}

fn file_of(result: coverage::MappingResult, name: const u8[:]) -> const u8[:] {
    var at = 0;
    while at < result.functions.len {
        if result.functions[at].qualified_name == name {
            return result.files[at];
        }
        at += 1;
    }
    return "";
}

fn warning_codes(result: coverage::MappingResult) -> u8[>..] {
    var out: u8[>..] = [];
    for warning in result.warnings {
        out.append(warning.code);
        out.push('\n');
    }
    return out;
}

fn test_exact_and_prefix_mapping(outer: goosetest::Test&) {
    let sources: const u8[:][2] = [
        "fn alpha_beta() {}\n",
        "namespace alpha;\nfn beta() {}\nfn known() {}\nfn span<T>(x: T) {}\nfn span_i64() {}\n",
    ];
    let symbols: coverage::SymbolCount[8] = [
        coverage::SymbolCount {
            name: "alpha_beta_g",
            hits: 1
        },
        coverage::SymbolCount {
            name: "alpha_beta_g5",
            hits: 2
        },
        coverage::SymbolCount {
            name: "alpha_known_g5",
            hits: 3
        },
        coverage::SymbolCount {
            name: "alpha_known_g5_7",
            hits: 4
        },
        coverage::SymbolCount {
            name: "alpha_span_i64_g5",
            hits: 5
        },
        coverage::SymbolCount {
            name: "alpha_span_i64_T_g5",
            hits: 6
        },
        coverage::SymbolCount {
            name: "alpha_span_bool_g5",
            hits: 7
        },
        coverage::SymbolCount {
            name: "alpha_span_T_g5",
            hits: 8
        },
    ];
    with_mapping(sources[..], symbols[..]) {
        result =>
        assert(result.error == coverage::MappingError.None);
        assert(result.functions.len == 5);
        assert(result.files.len == 5);
        assert(result.warnings.len == 0);
        assert(result.mapped == 8);
        assert(result.ignored == 0);
        assert(hits_of(result, "alpha_beta") == 1);
        assert(hits_of(result, "alpha::beta") == 2);
        assert(hits_of(result, "alpha::known") == 7);
        assert(hits_of(result, "alpha::span_i64") == 11);
        assert(hits_of(result, "alpha::span<T>") == 15);
        assert(covered_of(result, "alpha::known"));
        assert(covered_of(result, "alpha::span<T>"));
        assert(line_of(result, "alpha_beta") == 1);
        assert(line_of(result, "alpha::beta") == 2);
        assert(line_of(result, "alpha::known") == 3);
        assert(line_of(result, "alpha::span_i64") == 5);
        assert(file_of(result, "alpha_beta") == "src/a.goose");
        assert(file_of(result, "alpha::known") == "src/b.goose");
    }
}

fn test_namespace_length_mapping(outer: goosetest::Test&) {
    let sources: const u8[:][2] = [
        "namespace a;\nfn b_c() {}\n",
        "namespace a_b;\nfn c() {}\n",
    ];
    let symbols: coverage::SymbolCount[2] = [
        coverage::SymbolCount {
            name: "a_b_c_g1",
            hits: 9
        },
        coverage::SymbolCount {
            name: "a_b_c_g3",
            hits: 10
        },
    ];
    with_mapping(sources[..], symbols[..]) {
        result =>
        assert(result.error == coverage::MappingError.None);
        assert(result.functions.len == 2);
        assert(result.warnings.len == 0);
        assert(result.mapped == 2);
        assert(hits_of(result, "a::b_c") == 9);
        assert(hits_of(result, "a_b::c") == 10);
        assert(file_of(result, "a::b_c") == "src/a.goose");
        assert(file_of(result, "a_b::c") == "src/b.goose");
    }
}

fn test_generic_and_method_aggregation(outer: goosetest::Test&) {
    let sources: const u8[:][1] = [
        "namespace demo;\nfn span<T>(x: T) {}\nfn Type::method<T>(x: T) {}\n",
    ];
    let symbols: coverage::SymbolCount[4] = [
        coverage::SymbolCount {
            name: "demo_span_T_g4",
            hits: 2
        },
        coverage::SymbolCount {
            name: "demo_span_i64_g4",
            hits: 3
        },
        coverage::SymbolCount {
            name: "Type_method_T_g4",
            hits: 4
        },
        coverage::SymbolCount {
            name: "Type_method_i64_g4",
            hits: 1
        },
    ];
    with_mapping(sources[..], symbols[..]) {
        result =>
        assert(result.error == coverage::MappingError.None);
        assert(result.functions.len == 2);
        assert(result.warnings.len == 0);
        assert(result.mapped == 4);
        assert(hits_of(result, "demo::span<T>") == 5);
        assert(hits_of(result, "Type::method<T>") == 5);
        assert(line_of(result, "demo::span<T>") == 2);
        assert(line_of(result, "Type::method<T>") == 3);
        assert(file_of(result, "demo::span<T>") == "src/a.goose");
    }
}

fn test_ambiguous_symbol_omitted(outer: goosetest::Test&) {
    let sources: const u8[:][3] = [
        "namespace dup;\nfn alpha() {}\n",
        "namespace dup;\nfn alpha() {}\n",
        "namespace same;\nfn beta() {}\nfn beta() {}\n",
    ];
    let symbols: coverage::SymbolCount[2] = [
        coverage::SymbolCount {
            name: "dup_alpha_g3",
            hits: 5
        },
        coverage::SymbolCount {
            name: "same_beta_g4",
            hits: 6
        },
    ];
    with_mapping(sources[..], symbols[..]) {
        result =>
        assert(result.error == coverage::MappingError.None);
        assert(result.functions.len == 4);
        assert(result.mapped == 0);
        assert(result.ambiguous == 1);
        assert(result.conflicts == 1);
        assert(result.warnings.len == 2);
        assert(warning_codes(result) ==
            "coverage_symbol_ambiguous\ncoverage_symbol_conflict\n");
        assert(result.warnings[0].target == "dup_alpha_g3");
        assert(result.warnings[1].target == "same_beta_g4");
        assert(hits_of(result, "dup::alpha") == 0);
        assert(hits_of(result, "same::beta") == 0);
        assert(!covered_of(result, "dup::alpha"));
        assert(!covered_of(result, "same::beta"));
    }
}

fn test_runtime_symbols_ignored(outer: goosetest::Test&) {
    let sources: const u8[:][1] = [
        "namespace alpha;\nfn known() {}\n",
    ];
    let symbols: coverage::SymbolCount[8] = [
        coverage::SymbolCount {
            name: "alpha_known_g5",
            hits: 2
        },
        coverage::SymbolCount {
            name: "gs_panic",
            hits: 1
        },
        coverage::SymbolCount {
            name: "GS_DIVOPS_S",
            hits: 1
        },
        coverage::SymbolCount {
            name: "__llvm_profile_write_file",
            hits: 1
        },
        coverage::SymbolCount {
            name: "gt_process_run",
            hits: 1
        },
        coverage::SymbolCount {
            name: "goosetest_generated_run_all_g19",
            hits: 1
        },
        coverage::SymbolCount {
            name: "c_sum",
            hits: 1
        },
        coverage::SymbolCount {
            name: "process_Outcome_g7_Exited_g_k",
            hits: 1
        },
    ];
    with_mapping(sources[..], symbols[..]) {
        result =>
        assert(result.error == coverage::MappingError.None);
        assert(result.functions.len == 1);
        assert(result.warnings.len == 0);
        assert(result.mapped == 1);
        assert(result.ignored == 7);
        assert(hits_of(result, "alpha::known") == 2);
        assert(line_of(result, "alpha::known") == 2);
        assert(file_of(result, "alpha::known") == "src/a.goose");
    }
}

fn test_mapping_limits(outer: goosetest::Test&) {
    let sources: const u8[:][1] = ["fn alpha_beta() {}\n"];
    let symbols: coverage::SymbolCount[2] = [
        coverage::SymbolCount {
            name: "alpha_beta_g",
            hits: 1
        },
        coverage::SymbolCount {
            name: "alpha_beta_g",
            hits: 2
        },
    ];
    with_mapping(sources[..], symbols[..], coverage::MappingLimits {
            max_symbols: 1,
            ..
        }) {
        result =>
        assert(result.error == coverage::MappingError.SymbolLimit);
        assert(result.functions.len == 0);
    }
    with_mapping(sources[..], symbols[0..1], coverage::MappingLimits {
            max_name_bytes: 4,
            ..
        }) {
        result =>
        assert(result.error == coverage::MappingError.NameLimit);
        assert(result.functions.len == 0);
    }
    let duplicated: const u8[:][2] = [
        "namespace dup;\nfn alpha() {}\n",
        "namespace dup;\nfn alpha() {}\n",
    ];
    let ambiguous: coverage::SymbolCount[1] = [
        coverage::SymbolCount {
            name: "dup_alpha_g3",
            hits: 1
        },
    ];
    with_mapping(duplicated[..], ambiguous[..], coverage::MappingLimits {
            max_warnings: 0,
            ..
        }) {
        result =>
        assert(result.error == coverage::MappingError.WarningLimit);
        assert(result.functions.len == 0);
    }
    let negative: coverage::SymbolCount[1] = [
        coverage::SymbolCount {
            name: "alpha_beta_g",
            hits: -1
        },
    ];
    with_mapping(sources[..], negative[..]) {
        result =>
        assert(result.error == coverage::MappingError.NegativeHits);
    }
}

fn test_mapping_scales(outer: goosetest::Test&) {
    var source: u8[>..] = [];
    source.append("namespace scale;\n");
    var index = 0;
    while index < 512 {
        source.append("fn f");
        source.append(str(index));
        source.append("() {}\n");
        index += 1;
    }
    var names: u8[>..] = [];
    var offsets: i64[>..] = [];
    var lengths: i64[>..] = [];
    index = 0;
    while index < 512 {
        let name = str("scale_f", index, "_g5");
        offsets.push(names.len);
        lengths.push(name.len);
        names.append(name[..]);
        index += 1;
    }
    var symbols: coverage::SymbolCount[>..] = [];
    index = 0;
    while index < 512 {
        symbols.push(coverage::SymbolCount {
                name: names[offsets[index]..offsets[index] + lengths[index]],
                hits: 1,
            });
        index += 1;
    }
    let sources: const u8[:][1] = [source[..]];
    with_mapping(sources[..], symbols[..]) {
        result =>
        assert(result.error == coverage::MappingError.None);
        assert(result.functions.len == 512);
        assert(result.warnings.len == 0);
        assert(result.mapped == 512);
        assert(hits_of(result, "scale::f0") == 1);
        assert(hits_of(result, "scale::f511") == 1);
        assert(line_of(result, "scale::f0") == 2);
        assert(line_of(result, "scale::f511") == 513);
        assert(file_of(result, "scale::f0") == "src/a.goose");
    }
}
