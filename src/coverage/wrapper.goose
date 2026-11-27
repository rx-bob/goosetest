// Compiler wrapper forwards compiler stages, instruments C, logs sources, and never recurses.
namespace coverage_wrapper;

import os;

import src.platform.coverage_io;

enum Provider {
    None,
    Llvm,
    Gcov
}
enum Invocation {
    Probe,
    Forward,
    Compile,
    Link
}
struct Config {
    real_compiler: const u8[:] = "",
    provider: Provider = Provider.None,
    shim: const u8[:] = "",
    log: const u8[:] = "",
}

fn enabled() -> bool {
    var value: u8[>..] = [];
    return env("GOOSETEST_COVERAGE_CC", value) && value == "1";
}

fn parse_provider(name: const u8[:]) -> Provider {
    if name == "llvm" {
        return Provider.Llvm;
    }
    if name == "gcov" {
        return Provider.Gcov;
    }
    return Provider.None;
}

fn classify(args: const u8[:][:]) -> Invocation {
    for arg in args {
        if arg == "--version" || arg == "-v" || arg == "-dumpversion" || arg == "-dumpmachine" || arg == "--help" {
            return Invocation.Probe;
        }
    }
    for arg in args {
        if arg == "-E" || arg == "-M" || arg == "-MM" {
            return Invocation.Forward;
        }
    }
    for arg in args {
        if arg == "-c" {
            return Invocation.Compile;
        }
    }
    return Invocation.Link;
}

fn append_provider(out: const u8[:][>..]&, provider: Provider) -> bool {
    if provider == Provider.Llvm {
        out.push("-fprofile-instr-generate");
        out.push("-fcoverage-mapping");
        return true;
    }
    if provider == Provider.Gcov {
        out.push("--coverage");
        return true;
    }
    return false;
}

fn build_arguments(out: const u8[:][>..]&, args: const u8[:][:], config: Config, invocation: Invocation) -> bool {
    if config.real_compiler.len == 0 {
        return false;
    }
    out.push(config.real_compiler);
    for arg in args {
        out.push(arg);
    }
    if invocation == Invocation.Probe || invocation == Invocation.Forward {
        return true;
    }
    if !append_provider(out, config.provider) {
        return false;
    }
    if invocation == Invocation.Link {
        if config.shim.len == 0 {
            return false;
        }
        out.push(config.shim);
    }
    return true;
}

fn shim_source(provider: Provider) -> u8[>..] {
    var source: u8[>..] = [];
    source.append("#include <stdlib.h>\n");
    source.append("#include <unistd.h>\n\n");
    if provider == Provider.Llvm {
        source.append("void __llvm_profile_write_file(void);\n\n");
        source.append("_Noreturn void _Exit(int status) {\n");
        source.append("    __llvm_profile_write_file();\n");
        source.append("    _exit(status);\n");
        source.append("}\n");
    } else if provider == Provider.Gcov {
        source.append("void __gcov_dump(void);\n\n");
        source.append("_Noreturn void _Exit(int status) {\n");
        source.append("    __gcov_dump();\n");
        source.append("    _exit(status);\n");
        source.append("}\n");
    }
    return source;
}

fn write_shim(path: const u8[:], provider: Provider) -> bool {
    if path.len == 0 || provider == Provider.None {
        return false;
    }
    return write_file_atomic(path, shim_source(provider));
}

fn c_source(path: const u8[:]) -> bool {
    return path.len > 2 && path[0] != '-' && path[path.len - 2..] == ".c";
}

fn log_arguments(log: const u8[:], args: const u8[:][:]) -> bool {
    if log.len == 0 {
        return false;
    }
    for arg in args {
        if c_source(arg) && coverage_io::append_log(log, arg) != 0 {
            return false;
        }
    }
    return true;
}

fn execute(argv: const u8[:][:]) -> i32 {
    if argv.len == 0 {
        write_stderr("ERROR: coverage wrapper: missing compiler executable\n");
        return 2;
    }
    var packed: u8[>..] = [];
    for value, index in argv {
        if (index == 0 && value.len == 0) || value.len >= 65536 - packed.len {
            write_stderr("ERROR: coverage wrapper: argument list is too large\n");
            return 2;
        }
        for byte in value {
            if byte == 0 {
                write_stderr("ERROR: coverage wrapper: argument contains a NUL byte\n");
                return 2;
            }
        }
        packed.append(value);
        packed.push(0);
    }
    let code = coverage_io::execute(packed);
    if code != 0 {
        write_stderr(str("ERROR: coverage wrapper: cannot execute real compiler ", argv[0],
            " (errno ", -code, ")\n"));
        return 2;
    }
    return 0;
}

fn forward(real: const u8[:], args: const u8[:][:], invocation: Invocation) -> i32 {
    let config = Config {
        real_compiler: real,
    };
    var built: const u8[:][>..] = [];
    if !build_arguments(built, args, config, invocation) {
        write_stderr("ERROR: coverage wrapper: invalid probe arguments\n");
        return 2;
    }
    return execute(built);
}

fn run() -> i32 {
    var real: u8[>..] = [];
    if !env("GOOSETEST_COVERAGE_REAL_CC", real) || real.len == 0 {
        write_stderr("ERROR: coverage wrapper: GOOSETEST_COVERAGE_REAL_CC is not set\n");
        return 2;
    }
    var own_path: u8[>..] = [];
    if coverage_io::self_path(own_path) == 0 && own_path == real {
        write_stderr("ERROR: coverage wrapper: GOOSETEST_COVERAGE_REAL_CC points at goosetest itself\n");
        return 2;
    }
    let argv = args();
    if argv.len == 0 {
        write_stderr("ERROR: coverage wrapper: missing compiler arguments\n");
        return 2;
    }
    var compiler_args: const u8[:][>..] = [];
    for value in argv[1..] {
        compiler_args.push(value);
    }
    let invocation = classify(compiler_args);
    if invocation == Invocation.Probe || invocation == Invocation.Forward {
        return forward(real, compiler_args, invocation);
    }
    var provider_text: u8[>..] = [];
    if !env("GOOSETEST_COVERAGE_PROVIDER", provider_text) || provider_text.len == 0 {
        write_stderr("ERROR: coverage wrapper: GOOSETEST_COVERAGE_PROVIDER is not set\n");
        return 2;
    }
    let provider = parse_provider(provider_text);
    if provider == Provider.None {
        write_stderr("ERROR: coverage wrapper: GOOSETEST_COVERAGE_PROVIDER must be llvm or gcov\n");
        return 2;
    }
    var shim: u8[>..] = [];
    if invocation == Invocation.Link {
        if !env("GOOSETEST_COVERAGE_SHIM", shim) || shim.len == 0 {
            write_stderr("ERROR: coverage wrapper: GOOSETEST_COVERAGE_SHIM is not set\n");
            return 2;
        }
    }
    var log: u8[>..] = [];
    if !env("GOOSETEST_COVERAGE_LOG", log) || log.len == 0 {
        write_stderr("ERROR: coverage wrapper: GOOSETEST_COVERAGE_LOG is not set\n");
        return 2;
    }
    let config = Config {
        real_compiler: real,
        provider: provider,
        shim: shim,
        log: log,
    };
    var built: const u8[:][>..] = [];
    if !build_arguments(built, compiler_args, config, invocation) {
        write_stderr("ERROR: coverage wrapper: invalid compiler arguments\n");
        return 2;
    }
    if invocation == Invocation.Link && !write_shim(shim, provider) {
        write_stderr(str("ERROR: coverage wrapper: cannot write shim ", shim, "\n"));
        return 2;
    }
    if !log_arguments(log, compiler_args) {
        write_stderr(str("ERROR: coverage wrapper: cannot append coverage log ", log, "\n"));
        return 2;
    }
    return execute(built);
}
