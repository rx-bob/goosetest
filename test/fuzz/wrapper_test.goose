// Verify fuzz compiler wrapper argument rewriting and driver template generation.
namespace fuzz_wrapper_test;

import goosetest;
import src.fuzz.wrapper;

fn test_compile_args_inject_fuzzer_sanitizers(t: goosetest::Test&) {
    let config = fuzz_wrapper::Config {
        real_compiler: "/usr/bin/clang",
        sanitizers: true,
        ..
    };
    let incoming: const u8[:][4] = ["-O0", "-g", "-c", "shim.c"];
    var out: const u8[:][>..] = [];
    t.assert_true(fuzz_wrapper::build_compile_args(out, incoming, config));
    t.assert_eq("/usr/bin/clang", out[0]);
    t.assert_true(contains_arg(out[..], "-fsanitize=fuzzer-no-link,address,undefined"));
    t.assert_false(contains_arg(out[..], "-O0"));
}

fn test_link_args_strip_shared_and_add_driver(t: goosetest::Test&) {
    let config = fuzz_wrapper::Config {
        real_compiler: "/usr/bin/clang",
        fuzz_dir: "/tmp/fuzz",
        driver: "/tmp/fuzz/fuzz_driver.c",
        sanitizers: false,
        ..
    };
    let incoming: const u8[:][9] = [
        "-O0", "-shared", "-Xlinker", "-soname", "-Xlinker", "libx.so",
        "runner.c", "-o", "/tmp/fuzz/fuzzer"
    ];
    var out: const u8[:][>..] = [];
    t.assert_true(fuzz_wrapper::build_link_args(out, incoming, config, "-I/tmp/fuzz"));
    t.assert_true(contains_arg(out[..], "-fsanitize=fuzzer"));
    t.assert_true(contains_arg(out[..], "/tmp/fuzz/fuzz_driver.c"));
    t.assert_false(contains_arg(out[..], "-shared"));
    t.assert_false(contains_arg(out[..], "-soname"));
    t.assert_false(contains_arg(out[..], "libx.so"));
}

fn test_honggfuzz_args_omit_libfuzzer_flag(t: goosetest::Test&) {
    let san_cfg = fuzz_wrapper::Config {
        real_compiler: "/usr/bin/hfuzz-cc",
        engine: "honggfuzz",
        fuzz_dir: "/tmp/fuzz",
        driver: "/tmp/fuzz/fuzz_driver.c",
        sanitizers: true,
    };
    let incoming: const u8[:][4] = ["-O0", "-g", "-c", "shim.c"];
    var compile_out: const u8[:][>..] = [];
    t.assert_true(fuzz_wrapper::build_compile_args(compile_out, incoming, san_cfg));
    t.assert_true(contains_arg(compile_out[..], "-fsanitize=address,undefined"));
    t.assert_false(contains_arg(compile_out[..], "-fsanitize=fuzzer-no-link,address,undefined"));

    let nosan_cfg = fuzz_wrapper::Config {
        real_compiler: "/tmp/bin/hfuzz-gcc",
        engine: "honggfuzz",
        fuzz_dir: "/tmp/fuzz",
        driver: "/tmp/fuzz/fuzz_driver.c",
        sanitizers: false,
    };
    let link_in: const u8[:][4] = ["-shared", "a.o", "-o", "f"];
    var link_out: const u8[:][>..] = [];
    t.assert_true(fuzz_wrapper::build_link_args(link_out, link_in, nosan_cfg, "-I/tmp/fuzz"));
    t.assert_false(contains_arg(link_out[..], "-fsanitize=fuzzer"));
    t.assert_false(contains_arg(link_out[..], "-fsanitize=address,undefined"));
    t.assert_true(contains_arg(link_out[..], "/tmp/fuzz/fuzz_driver.c"));
}

fn test_driver_source_has_libfuzzer_hooks(t: goosetest::Test&) {
    let src = fuzz_wrapper::driver_source();
    t.assert_contains("LLVMFuzzerInitialize", src);
    t.assert_contains("LLVMFuzzerTestOneInput", src);
    t.assert_contains("goosetest_fuzz_one", src);
    t.assert_contains("void _Exit(int status)", src);
}

fn contains_arg(args: const u8[:][:], needle: const u8[:]) -> bool {
    for item in args {
        if item == needle {
            return true;
        }
    }
    return false;
}
