// Compiler wrapper tests cover probe forwarding, stage flags, link shim, bounded log, and self path.
namespace coverage_wrapper_test;

import os;
import std;

import goosetest;
import src.coverage.wrapper;
import src.platform.coverage_io;
import test_support.selfhost;

fn has(values: const u8[:][:], value: const u8[:]) -> bool {
    for item in values {
        if item == value {
            return true;
        }
    }
    return false;
}

fn test_probe_not_instrumented(outer: goosetest::Test&) {
    let config = coverage_wrapper::Config {
        real_compiler: "/usr/bin/clang",
        provider: coverage_wrapper::Provider.Llvm,
    };
    let probes: const u8[:][5] = ["--version", "-v", "-dumpversion", "-dumpmachine", "--help"];
    for probe in probes {
        let args: const u8[:][1] = [probe];
        assert(coverage_wrapper::classify(args) == coverage_wrapper::Invocation.Probe);
        var argv: const u8[:][>..] = [];
        assert(coverage_wrapper::build_arguments(argv, args, config, coverage_wrapper::Invocation.Probe));
        assert(argv.len == 2);
        assert(argv[0] == "/usr/bin/clang");
        assert(argv[1] == probe);
        assert(!has(argv, "-fprofile-instr-generate"));
    }
}

fn test_compile_flags(outer: goosetest::Test&) {
    let args: const u8[:][3] = ["-O2", "-c", "/tmp/a.c"];
    assert(coverage_wrapper::classify(args) == coverage_wrapper::Invocation.Compile);
    let llvm = coverage_wrapper::Config {
        real_compiler: "/usr/bin/clang",
        provider: coverage_wrapper::Provider.Llvm,
    };
    var llvm_argv: const u8[:][>..] = [];
    assert(coverage_wrapper::build_arguments(llvm_argv, args, llvm, coverage_wrapper::Invocation.Compile));
    assert(llvm_argv.len == 6);
    assert(llvm_argv[2] == "-c");
    assert(llvm_argv[4] == "-fprofile-instr-generate");
    assert(llvm_argv[5] == "-fcoverage-mapping");
    let gcov = coverage_wrapper::Config {
        real_compiler: "/usr/bin/clang",
        provider: coverage_wrapper::Provider.Gcov,
    };
    var gcov_argv: const u8[:][>..] = [];
    assert(coverage_wrapper::build_arguments(gcov_argv, args, gcov, coverage_wrapper::Invocation.Compile));
    assert(gcov_argv.len == 5);
    assert(gcov_argv[4] == "--coverage");
}

fn test_link_includes_shim(outer: goosetest::Test&) {
    let args: const u8[:][3] = ["-O2", "-o", "/tmp/app"];
    assert(coverage_wrapper::classify(args) == coverage_wrapper::Invocation.Link);
    let config = coverage_wrapper::Config {
        real_compiler: "/usr/bin/clang",
        provider: coverage_wrapper::Provider.Llvm,
        shim: "/tmp/exit.c",
    };
    var argv: const u8[:][>..] = [];
    assert(coverage_wrapper::build_arguments(argv, args, config, coverage_wrapper::Invocation.Link));
    assert(argv.len == 7);
    assert(argv[5] == "-fcoverage-mapping");
    assert(argv[6] == "/tmp/exit.c");
}

fn test_shim_template(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let path = str(scratch, "/exit.c");
    assert(coverage_wrapper::write_shim(path, coverage_wrapper::Provider.Llvm));
    var llvm: u8[>..] = [];
    assert(read_file(path, llvm));
    assert(find(llvm, "__llvm_profile_write_file") >= 0);
    assert(find(llvm, "_Exit") >= 0);
    assert(coverage_wrapper::write_shim(path, coverage_wrapper::Provider.Gcov));
    var gcov: u8[>..] = [];
    assert(read_file(path, gcov));
    assert(find(gcov, "__gcov_dump") >= 0);
    assert(find(gcov, "_Exit") >= 0);
}

fn test_log_paths(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let source = str(scratch, "/a.c");
    let ignored = str(scratch, "/b.txt");
    assert(write_file(source, "int value;\n"));
    assert(write_file(ignored, "ignored\n"));
    let log = str(scratch, "/compiled-c.txt");
    let args: const u8[:][4] = ["-O2", "-c", source, ignored];
    assert(coverage_wrapper::log_arguments(log, args));
    var text: u8[>..] = [];
    assert(read_file(log, text));
    assert(text.len > 0);
    assert(text[0] == '/');
    assert(find(text, "/a.c\n") >= 0);
    assert(find(text, "b.txt") < 0);
    assert(coverage_wrapper::log_arguments(log, args));
    var twice: u8[>..] = [];
    assert(read_file(log, twice));
    assert(twice.len == text.len * 2);
}

fn test_self_path(outer: goosetest::Test&) {
    var path: u8[>..] = [];
    assert(coverage_io::self_path(path) == 0);
    assert(path.len > 1);
    assert(path[0] == '/');
    assert(file_exists(path));
}
