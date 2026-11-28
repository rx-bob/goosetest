// LLVM provider tests cover child environments, streaming function records, and missing tools.
namespace coverage_llvm_test;

import os;

import goosetest;
import src.coverage.llvm;
import src.coverage.llvm_parse;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

fn test_build_environment(outer: goosetest::Test&) {
    var storage: u8[>..] = [];
    var entries: const u8[:][>..] = [];
    let config = coverage::BuildConfig {
        real_compiler: "/usr/bin/clang",
        provider: "llvm",
        shim: "/tmp/exit.c",
        log: "/tmp/coverage.log",
    };
    assert(coverage::append_build_environment(entries, storage, config));
    assert(entries.len == 5);
    assert(entries[0] == "GOOSETEST_COVERAGE_CC=1");
    assert(entries[1] == "GOOSETEST_COVERAGE_PROVIDER=llvm");
    assert(entries[2] == "GOOSETEST_COVERAGE_REAL_CC=/usr/bin/clang");
    assert(entries[3] == "GOOSETEST_COVERAGE_SHIM=/tmp/exit.c");
    assert(entries[4] == "GOOSETEST_COVERAGE_LOG=/tmp/coverage.log");
    var test_storage: u8[>..] = [];
    var test_entries: const u8[:][>..] = [];
    assert(coverage::append_test_environment(test_entries, test_storage, "/tmp/profiles"));
    assert(test_entries.len == 1);
    assert(test_entries[0] == "LLVM_PROFILE_FILE=/tmp/profiles/%p.profraw");
    for entry in test_entries {
        assert(entry != "GOOSETEST_COVERAGE_CC=1");
    }
    var empty: const u8[:][>..] = [];
    var empty_storage: u8[>..] = [];
    assert(!coverage::append_build_environment(empty, empty_storage, coverage::BuildConfig {
            ..
        }));
}

fn test_parse_function_records(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let path = str(root, "/export.json");
    var json: u8[>..] = [];
    json.append("{\"data\":[{\"functions\":[{\"name\":\"alpha_beta_g\",\"count\":3,");
    json.append("\"regions\":[[1,1,1,10,3,0,0,0]],\"branches\":[],\"filenames\":[\"/p/a.c\"]},");
    json.append("{\"name\":\"never_g\",\"count\":0,\"regions\":[],\"branches\":[],\"filenames\":[]},");
    json.append("{\"count\":7,\"name\":\"alpha_known_g5\",\"filenames\":[\"/p/a.c\",\"/p/h.h\"]}],");
    json.append("\"files\":[],\"totals\":{}}]}");
    assert(write_file(path, json));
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
    assert(result.error == coverage::ParseError.None);
    assert(result.symbols.len == 3);
    assert(result.symbols[0].name == "alpha_beta_g");
    assert(result.symbols[0].hits == 3);
    assert(result.symbols[1].name == "never_g");
    assert(result.symbols[1].hits == 0);
    assert(result.symbols[2].name == "alpha_known_g5");
    assert(result.symbols[2].hits == 7);
}

fn test_profile_tools(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let profiles = str(root, "/profiles");
    assert(make_dir(profiles));
    assert(write_file(str(profiles, "/run.profraw"), "raw"));
    let profdata_tool = str(root, "/fake-profdata");
    assert(write_file(profdata_tool,
        "#!/usr/bin/env ruby\nFile.write(ARGV[ARGV.index('-o') + 1], 'merged')\n"));
    let cov_tool = str(root, "/fake-cov");
    assert(write_file(cov_tool,
        "#!/usr/bin/env ruby\nputs '{\"data\":[{\"functions\":[{\"name\":\"alpha_g\",\"count\":2}]}]}'\n"));
    assert(filesystem_support::chmod(profdata_tool, 493) == 0);
    assert(filesystem_support::chmod(cov_tool, 493) == 0);
    let tools = coverage::Tools {
        profdata: profdata_tool,
        cov: cov_tool,
    };
    let limits = process::Limits {
        deadline_ms: 5000,
        grace_ms: 100,
    };
    let profdata = str(root, "/run.profdata");
    assert(coverage::merge_profiles(tools, profiles, profdata, limits) == coverage::ProviderError.None);
    var merged: u8[>..] = [];
    assert(read_file(profdata, merged));
    assert(merged == "merged");
    let export_path = str(root, "/export.json");
    assert(coverage::export_coverage(tools, "/tmp/program", profdata, export_path, limits)
        == coverage::ProviderError.None);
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
    let parsed = coverage::parse_export(export_path, buffers);
    assert(parsed.error == coverage::ParseError.None);
    assert(parsed.symbols.len == 1);
    assert(parsed.symbols[0].name == "alpha_g");
    assert(parsed.symbols[0].hits == 2);
}

fn test_missing_tool(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    assert(write_file(str(root, "/run.profraw"), ""));
    let tools = coverage::Tools {
        profdata: "/definitely/missing/llvm-profdata",
        cov: "/definitely/missing/llvm-cov",
    };
    let limits = process::Limits {
        deadline_ms: 1000,
        grace_ms: 0,
    };
    let merged = coverage::merge_profiles(tools, root, str(root, "/run.profdata"), limits);
    assert(merged == coverage::ProviderError.MissingTool);
    let exported = coverage::export_coverage(tools, "/tmp/program", str(root, "/run.profdata"),
        str(root, "/export.json"), limits);
    assert(exported == coverage::ProviderError.MissingTool);
}
