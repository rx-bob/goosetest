// Verify honggfuzz argv construction, non-destructive seed sync and exit classification.
namespace fuzz_honggfuzz_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.fuzz.honggfuzz;
import src.platform.process;
import src.platform.staging;
import test_support.selfhost;

fn test_build_argv_sets_persistent_and_limits(t: goosetest::Test&) {
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    arguments::consume(options, "fuzz");
    arguments::consume(options, "--fuzz-engine");
    arguments::consume(options, "honggfuzz");
    arguments::consume(options, "--fuzz-time-seconds");
    arguments::consume(options, "15");
    arguments::consume(options, "--fuzz-runs");
    arguments::consume(options, "4000");
    arguments::finish(options);
    t.assert_eq(0, options.error.len);

    var argv: const u8[:][>..] = [];
    var time_text: u8[>..] = [];
    var runs_text: u8[>..] = [];
    fuzz_honggfuzz::build_argv(argv, options, "/usr/bin/honggfuzz", fuzz_honggfuzz::RunPaths {
        binary: "/tmp/fuzzer",
        corpus: "/tmp/corpus",
        artifacts: "/tmp/artifacts",
        work: "/tmp/work",
        report: "/tmp/work/HONGGFUZZ.REPORT.TXT",
        seed_dir: "",
    }, fuzz_honggfuzz::ArgStorage {
        time_text: time_text,
        runs_text: runs_text,
    });
    t.assert_eq("/usr/bin/honggfuzz", argv[0]);
    t.assert_true(has_pair(argv[..], "--crashdir", "/tmp/artifacts"));
    t.assert_true(has_pair(argv[..], "--exit_code_upon_crash", "77"));
    t.assert_true(has_pair(argv[..], "--run_time", "15"));
    t.assert_true(has_pair(argv[..], "-N", "4000"));
    t.assert_eq("/tmp/fuzzer", argv[argv.len - 1]);
}

fn test_sync_seeds_copies_without_overwrite(t: goosetest::Test&) {
    let scratch = selfhost::scratch(t);
    let seed_dir = str(scratch, "/testdata/fuzz/demo/fuzz_parse");
    let corpus = str(scratch, "/corpus");
    t.assert_eq(0, staging::ensure_dir(seed_dir[..]));
    t.assert_eq(0, staging::ensure_dir(corpus[..]));
    t.assert_true(write_file(str(seed_dir, "/a.bin"), "alpha"));
    t.assert_true(write_file(str(seed_dir, "/.hidden"), "skip"));
    t.assert_true(write_file(str(corpus, "/existing.bin"), "keep"));
    t.assert_true(write_file(str(seed_dir, "/existing.bin"), "new"));

    t.assert_eq(0, fuzz_honggfuzz::sync_seeds(scratch, "testdata/fuzz/demo/fuzz_parse", corpus[..]));
    var copied: u8[>..] = [];
    t.assert_true(read_file(str(corpus, "/a.bin"), copied));
    t.assert_eq("alpha", copied[..]);
    t.assert_false(file_exists(str(corpus, "/.hidden")));
    var kept: u8[>..] = [];
    t.assert_true(read_file(str(corpus, "/existing.bin"), kept));
    t.assert_eq("keep", kept[..]);
}

fn test_classify_honggfuzz_distinguishes_crash(t: goosetest::Test&) {
    let ok = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        ..
    };
    t.assert_eq(0, fuzz_honggfuzz::classify_run(ok, "id", "/tmp/art"));
    let crash = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 77,
        ..
    };
    t.assert_eq(1, fuzz_honggfuzz::classify_run(crash, "id", "/tmp/art"));
    let tool_err = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 1,
        ..
    };
    t.assert_eq(2, fuzz_honggfuzz::classify_run(tool_err, "id", "/tmp/art"));
}

fn has_pair(argv: const u8[:][:], flag: const u8[:], value: const u8[:]) -> bool {
    var index: i64 = 0;
    while index + 1 < argv.len {
        if argv[index] == flag && argv[index + 1] == value {
            return true;
        }
        index += 1;
    }
    return false;
}
