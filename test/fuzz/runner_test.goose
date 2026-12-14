// Verify fuzz runner directory naming and deadline classification helpers.
namespace fuzz_runner_test;

import goosetest;
import src.arguments;
import src.discovery.declarations;
import src.discovery.manifest;
import src.discovery.model;
import src.fuzz.runner;
import src.platform.process;

fn test_case_dir_joins_namespace_and_fn(t: goosetest::Test&) {
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var error_path: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, error_path);
    let source = """
namespace wire_fuzz;

fn fuzz_header(data: const u8[:]) {
    assert(data.len >= 0);
}
""";
    discovery::parse_file(manifest, "fuzz/wire_fuzz.goose", source, discovery::RootKind.Fuzz);
    let dir = fuzz::case_directory_name(manifest, 0);
    t.assert_eq("wire_fuzz__fuzz_header", dir);
}

fn test_fuzz_deadline_pads_fuzz_time(t: goosetest::Test&) {
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    arguments::consume(options, "fuzz");
    arguments::consume(options, "--fuzz-time-seconds");
    arguments::consume(options, "20");
    arguments::finish(options);
    t.assert_eq(0, options.error.len);
    t.assert_eq(50, fuzz::fuzz_deadline_seconds(options));
}

fn test_classify_fuzz_run_maps_outcomes(t: goosetest::Test&) {
    let ok = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        ..
    };
    t.assert_eq(0, fuzz::classify_fuzz_run(ok, "id", "/tmp/art"));
    let crash = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 77,
        ..
    };
    t.assert_eq(1, fuzz::classify_fuzz_run(crash, "id", "/tmp/art"));
    let cancelled = process::ProcessResult {
        outcome: process::Outcome.Cancelled,
        signal: 2,
        ..
    };
    t.assert_eq(130, fuzz::classify_fuzz_run(cancelled, "id", "/tmp/art"));
}
