// Verify fuzz engine naming, wrapper detection, cache partitioning and compiler constraints.
namespace fuzz_engine_test;

import goosetest;
import src.fuzz.engine;
import test_support.selfhost;

fn test_engine_names_and_validation(t: goosetest::Test&) {
    t.assert_true(fuzz_engine::valid_engine_name("auto"));
    t.assert_true(fuzz_engine::valid_engine_name("libfuzzer"));
    t.assert_true(fuzz_engine::valid_engine_name("honggfuzz"));
    t.assert_false(fuzz_engine::valid_engine_name("afl"));
    t.assert_eq(fuzz_engine::Engine.Auto, fuzz_engine::parse_engine("auto"));
    t.assert_eq(fuzz_engine::Engine.LibFuzzer, fuzz_engine::parse_engine("libfuzzer"));
    t.assert_eq(fuzz_engine::Engine.Honggfuzz, fuzz_engine::parse_engine("honggfuzz"));
    t.assert_eq("libfuzzer", fuzz_engine::engine_name(fuzz_engine::Engine.LibFuzzer));
    t.assert_eq("honggfuzz", fuzz_engine::engine_name(fuzz_engine::Engine.Honggfuzz));
}

fn test_hfuzz_wrapper_detection(t: goosetest::Test&) {
    t.assert_true(fuzz_engine::is_hfuzz_wrapper("hfuzz-cc"));
    t.assert_true(fuzz_engine::is_hfuzz_wrapper("/usr/bin/hfuzz-clang"));
    t.assert_true(fuzz_engine::is_hfuzz_wrapper("/tmp/bin/hfuzz-gcc"));
    t.assert_false(fuzz_engine::is_hfuzz_wrapper("/usr/bin/clang"));
    t.assert_false(fuzz_engine::is_hfuzz_wrapper("/usr/bin/gcc"));
    t.assert_true(fuzz_engine::hfuzz_wrapper_is_gcc("/tmp/bin/hfuzz-gcc"));
    t.assert_false(fuzz_engine::hfuzz_wrapper_is_gcc("/usr/bin/hfuzz-cc"));
}

fn test_cache_partitions_separate_engines(t: goosetest::Test&) {
    t.assert_eq("fuzz-libfuzzer", fuzz_engine::cache_partition(
        fuzz_engine::Engine.LibFuzzer, fuzz_engine::CompilerFamily.Clang, false));
    t.assert_eq("fuzz-libfuzzer-nosan", fuzz_engine::cache_partition(
        fuzz_engine::Engine.LibFuzzer, fuzz_engine::CompilerFamily.Clang, true));
    t.assert_eq("fuzz-honggfuzz-clang", fuzz_engine::cache_partition(
        fuzz_engine::Engine.Honggfuzz, fuzz_engine::CompilerFamily.Clang, false));
    t.assert_eq("fuzz-honggfuzz-clang-nosan", fuzz_engine::cache_partition(
        fuzz_engine::Engine.Honggfuzz, fuzz_engine::CompilerFamily.Clang, true));
    t.assert_eq("fuzz-honggfuzz-gcc", fuzz_engine::cache_partition(
        fuzz_engine::Engine.Honggfuzz, fuzz_engine::CompilerFamily.Gcc, false));
    t.assert_eq("fuzz-honggfuzz-gcc-nosan", fuzz_engine::cache_partition(
        fuzz_engine::Engine.Honggfuzz, fuzz_engine::CompilerFamily.Gcc, true));
}

fn test_libfuzzer_rejects_hfuzz_wrapper(t: goosetest::Test&) {
    let scratch = selfhost::scratch(t);
    let plan = fuzz_engine::resolve(fuzz_engine::Request {
        engine: fuzz_engine::Engine.LibFuzzer,
        fuzz_cc: "/usr/bin/hfuzz-cc",
        project: scratch,
        scratch: scratch,
        ..
    });
    t.assert_eq(2, plan.status);
    t.assert_contains("honggfuzz", plan.error[..]);
}
