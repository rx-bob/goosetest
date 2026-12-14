// Verify libFuzzer entry generation for both 1-arg and 2-arg fuzz targets plus cold sibling refs.
namespace fuzz_generate_test;

import goosetest;
import src.discovery.declarations;
import src.discovery.manifest;
import src.discovery.model;
import src.fuzz.generate;
import src.generation.model;

fn test_two_arg_fuzz_entry_with_cold_refs(t: goosetest::Test&) {
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var error_path: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, error_path);
    let source = """
namespace sample_fuzz;

import goosetest;

fn fuzz_primary(t: goosetest::Test&, data: const u8[:]) {
    t.assert_true(data.len >= 0);
}

fn fuzz_sibling(t: goosetest::Test&, data: const u8[:]) {
    t.assert_true(data.len >= 0);
}
""";
    discovery::parse_file(manifest, "fuzz/sample_fuzz.goose", source, discovery::RootKind.Fuzz);
    manifest.complete = true;
    var out_src: u8[>..] = [];
    var out_err: u8[>..] = [];
    var output = generation::new_output(out_src, out_err);
    let empty_pkgs: generation::PackageImport[0] = [];
    let spec = generation::RootSpec {
        packages: empty_pkgs,
    };
    fuzz::generate_entry(output, manifest, 0, spec);
    t.assert_eq(0, generation::status(output));
    t.assert_contains("export fn goosetest_fuzz_one(data: const u8[:])", out_src);
    t.assert_contains("sample_fuzz::fuzz_primary(t, data);", out_src);
    t.assert_contains("sample_fuzz::fuzz_sibling(t, \"\"[..0]);", out_src);
}

fn test_generates_one_arg_fuzz_entry(t: goosetest::Test&) {
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var error_path: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, error_path);
    let source = """
namespace raw_fuzz;

fn fuzz_bytes(data: const u8[:]) {
    assert(data.len >= 0);
}
""";
    discovery::parse_file(manifest, "fuzz/raw_fuzz.goose", source, discovery::RootKind.Fuzz);
    manifest.complete = true;
    var out_src: u8[>..] = [];
    var out_err: u8[>..] = [];
    var output = generation::new_output(out_src, out_err);
    let empty_pkgs: generation::PackageImport[0] = [];
    let spec = generation::RootSpec {
        packages: empty_pkgs,
    };
    fuzz::generate_entry(output, manifest, 0, spec);
    t.assert_eq(0, generation::status(output));
    t.assert_contains("raw_fuzz::fuzz_bytes(data);", out_src);
}
