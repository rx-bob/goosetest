// Compiler wrapper intercepts goose build --shared to produce a libFuzzer or honggfuzz binary.
namespace fuzz_wrapper;

import os;
import std;

import src.coverage.wrapper;
import src.platform.coverage_io;

struct Config {
    real_compiler: const u8[:] = "",
    engine: const u8[:] = "libfuzzer",
    fuzz_dir: const u8[:] = "",
    driver: const u8[:] = "",
    sanitizers: bool = true,
}

fn enabled() -> bool {
    var value: u8[>..] = [];
    return env("GOOSETEST_FUZZ_CC", value) && value == "1";
}

fn is_install_name_flag(arg: const u8[:]) -> bool {
    return arg.len >= 18 && arg[..18] == "-Wl,-install_name,";
}

fn sanitize_flag(engine: const u8[:], compile_only: bool, sanitizers: bool) -> const u8[:] {
    if engine == "honggfuzz" {
        if sanitizers {
            return "-fsanitize=address,undefined";
        }
        return "";
    }
    if compile_only {
        if sanitizers {
            return "-fsanitize=fuzzer-no-link,address,undefined";
        }
        return "-fsanitize=fuzzer-no-link";
    }
    if sanitizers {
        return "-fsanitize=fuzzer,address,undefined";
    }
    return "-fsanitize=fuzzer";
}

fn build_compile_args(out: const u8[:][>..]&, args: const u8[:][:], config: Config) -> bool {
    if config.real_compiler.len == 0 {
        return false;
    }
    out.push(config.real_compiler);
    for arg in args {
        if arg == "-O0" {
            continue;
        }
        out.push(arg);
    }
    out.push("-O1");
    out.push("-g");
    out.push("-fno-omit-frame-pointer");
    let san = sanitize_flag(config.engine, true, config.sanitizers);
    if san.len > 0 {
        out.push(san);
    }
    return true;
}

fn build_link_args(
    out: const u8[:][>..]&, args: const u8[:][:], config: Config, include_flag: const u8[:]
) -> bool {
    if config.real_compiler.len == 0 || config.driver.len == 0 || include_flag.len == 0 {
        return false;
    }
    out.push(config.real_compiler);
    out.push("-O1");
    out.push("-g");
    out.push("-fno-omit-frame-pointer");
    let san = sanitize_flag(config.engine, false, config.sanitizers);
    if san.len > 0 {
        out.push(san);
    }
    out.push(include_flag);
    out.push(config.driver);
    var index: i64 = 0;
    while index < args.len {
        let arg = args[index];
        if arg == "-shared" || arg == "-O0" || is_install_name_flag(arg) {
            index += 1;
            continue;
        }
        if arg == "-Xlinker" && index + 3 < args.len && args[index + 1] == "-soname"
            && args[index + 2] == "-Xlinker" {
                index += 4;
                continue;
        }
        out.push(arg);
        index += 1;
    }
    return true;
}

fn driver_source() -> u8[>..] {
    var source: u8[>..] = [];
    source.append("#include <stddef.h>\n");
    source.append("#include <stdint.h>\n");
    source.append("#include <stdlib.h>\n");
    source.append("#include <unistd.h>\n");
    source.append("#include \"fuzz_target.h\"\n\n");
    source.append("_Noreturn void _Exit(int status) {\n");
    source.append("    if (status != 0) abort();\n");
    source.append("    _exit(status);\n");
    source.append("}\n\n");
    source.append("int LLVMFuzzerInitialize(int *argc, char ***argv) {\n");
    source.append("    goose_init(*argc, *argv);\n");
    source.append("    return 0;\n");
    source.append("}\n\n");
    source.append("int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {\n");
    source.append("    goosetest_fuzz_one((sl_u8){ (uint8_t *)data, (int64_t)size });\n");
    source.append("    return 0;\n");
    source.append("}\n");
    return source;
}

fn write_driver(path: const u8[:]) -> bool {
    if path.len == 0 {
        return false;
    }
    return write_file_atomic(path, driver_source());
}

fn run() -> i32 {
    var real: u8[>..] = [];
    if !env("GOOSETEST_FUZZ_REAL_CC", real) || real.len == 0 {
        write_stderr("ERROR: fuzz wrapper: GOOSETEST_FUZZ_REAL_CC is not set\n");
        return 2;
    }
    var own_path: u8[>..] = [];
    if coverage_io::self_path(own_path) == 0 && own_path == real {
        write_stderr("ERROR: fuzz wrapper: GOOSETEST_FUZZ_REAL_CC points at goosetest itself\n");
        return 2;
    }
    let argv = args();
    if argv.len == 0 {
        write_stderr("ERROR: fuzz wrapper: missing compiler arguments\n");
        return 2;
    }
    var compiler_args: const u8[:][>..] = [];
    for value in argv[1..] {
        compiler_args.push(value);
    }
    let invocation = coverage_wrapper::classify(compiler_args);
    if invocation == coverage_wrapper::Invocation.Probe
        || invocation == coverage_wrapper::Invocation.Forward {
            return coverage_wrapper::forward(real, compiler_args, invocation);
    }
    return run_instrumented(real[..], compiler_args[..], invocation);
}

fn run_instrumented(
    real: const u8[:], compiler_args: const u8[:][:], invocation: coverage_wrapper::Invocation
) -> i32 {
    var engine: u8[>..] = [];
    if !env("GOOSETEST_FUZZ_ENGINE", engine) || engine.len == 0 {
        engine.append("libfuzzer");
    }
    var san_text: u8[>..] = [];
    let sanitizers = !(env("GOOSETEST_FUZZ_SANITIZERS", san_text) && san_text == "0");
    var fuzz_dir: u8[>..] = [];
    var driver: u8[>..] = [];
    if invocation == coverage_wrapper::Invocation.Link {
        if !env("GOOSETEST_FUZZ_DIR", fuzz_dir) || fuzz_dir.len == 0 {
            write_stderr("ERROR: fuzz wrapper: GOOSETEST_FUZZ_DIR is not set\n");
            return 2;
        }
        if !env("GOOSETEST_FUZZ_DRIVER", driver) || driver.len == 0 {
            write_stderr("ERROR: fuzz wrapper: GOOSETEST_FUZZ_DRIVER is not set\n");
            return 2;
        }
    }
    let config = Config {
        real_compiler: real,
        engine: engine[..],
        fuzz_dir: fuzz_dir[..],
        driver: driver[..],
        sanitizers: sanitizers,
    };
    var built: const u8[:][>..] = [];
    var include_flag: u8[>..] = [];
    if invocation == coverage_wrapper::Invocation.Compile {
        if !build_compile_args(built, compiler_args, config) {
            write_stderr("ERROR: fuzz wrapper: invalid compile arguments\n");
            return 2;
        }
    } else {
        include_flag = str("-I", fuzz_dir);
        if !write_driver(driver[..]) {
            write_stderr(str("ERROR: fuzz wrapper: cannot write driver ", driver, "\n"));
            return 2;
        }
        if !build_link_args(built, compiler_args, config, include_flag[..]) {
            write_stderr("ERROR: fuzz wrapper: invalid link arguments\n");
            return 2;
        }
    }
    return coverage_wrapper::execute(built);
}
