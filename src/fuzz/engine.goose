// Fuzz engine and C compiler compatibility resolution for libFuzzer and honggfuzz.
namespace fuzz_engine;

import os;
import std;

import src.coverage.model;
import src.coverage.provider;
import src.platform.filesystem;
import src.platform.process;
import src.platform.staging;

enum Engine {
    Auto,
    LibFuzzer,
    Honggfuzz
}
enum CompilerFamily {
    Unknown,
    Clang,
    Gcc
}
struct Request {
    engine: Engine = Engine.Auto,
    fuzz_cc: const u8[:] = "",
    project: const u8[:] = "",
    scratch: const u8[:] = "",
    limits: process::Limits = process::Limits {
        ..
    },
}
struct Plan {
    engine: Engine = Engine.Auto,
    family: CompilerFamily = CompilerFamily.Unknown,
    compiler: u8[..4096] = [],
    hfuzz_cc_path: u8[..4096] = [],
    honggfuzz: u8[..4096] = [],
    error: u8[..512] = [],
    status: i32 = 0,
}
struct Probe {
    status: i32 = 2,
    family: CompilerFamily = CompilerFamily.Unknown,
}

fn parse_engine(value: const u8[:]) -> Engine {
    if value == "libfuzzer" {
        return Engine.LibFuzzer;
    }
    if value == "honggfuzz" {
        return Engine.Honggfuzz;
    }
    return Engine.Auto;
}

fn valid_engine_name(value: const u8[:]) -> bool {
    return value == "auto" || value == "libfuzzer" || value == "honggfuzz";
}

fn engine_name(engine: Engine) -> const u8[:] {
    match engine {
        Auto => {
            return "auto";
        },
        LibFuzzer => {
            return "libfuzzer";
        },
        Honggfuzz => {
            return "honggfuzz";
        },
    }
}

fn family_name(family: CompilerFamily) -> const u8[:] {
    match family {
        Clang => {
            return "clang";
        },
        Gcc => {
            return "gcc";
        },
        Unknown => {
            return "unknown";
        },
    }
}

fn basename(path: const u8[:]) -> const u8[:] {
    var start: i64 = 0;
    for byte, index in path {
        if byte == '/' {
            start = index + 1;
        }
    }
    return path[start..];
}

fn is_hfuzz_wrapper(path: const u8[:]) -> bool {
    let base = basename(path);
    return base.len >= 6 && base[..6] == "hfuzz-";
}

fn hfuzz_wrapper_is_gcc(path: const u8[:]) -> bool {
    return coverage::contains_text(basename(path), "gcc");
}

fn cache_partition(engine: Engine, family: CompilerFamily, no_sanitizers: bool) -> const u8[:] {
    if engine == Engine.Honggfuzz {
        if family == CompilerFamily.Gcc {
            return if no_sanitizers {
                "fuzz-honggfuzz-gcc-nosan"
            } else {
                "fuzz-honggfuzz-gcc"
            };
        }
        return if no_sanitizers {
            "fuzz-honggfuzz-clang-nosan"
        } else {
            "fuzz-honggfuzz-clang"
        };
    }
    return if no_sanitizers {
        "fuzz-libfuzzer-nosan"
    } else {
        "fuzz-libfuzzer"
    };
}

fn fail_plan(status: i32, message: const u8[:]) -> Plan {
    var plan = Plan {
        status: status,
        ..
    };
    plan.error.append(message);
    return plan;
}

fn family_from_backend(backend: coverage::Backend) -> CompilerFamily {
    if backend == coverage::Backend.Llvm {
        return CompilerFamily.Clang;
    }
    if backend == coverage::Backend.Gcov {
        return CompilerFamily.Gcc;
    }
    return CompilerFamily.Unknown;
}

fn probe_compiler(
    name: const u8[:], req: Request, path_out: u8[>..]&
) -> Probe {
    var path: u8[>..] = [];
    if !coverage::find_tool(name, path) {
        return Probe {
            status: 2,
            family: CompilerFamily.Unknown,
        };
    }
    var version: u8[>..] = [];
    let ran = coverage::version_text(path[..], req.project, req.scratch, req.limits, version);
    if ran.outcome == coverage::ProbeOutcome.Cancelled {
        return Probe {
            status: 128 + ran.signal,
            family: CompilerFamily.Unknown,
        };
    }
    if ran.outcome != coverage::ProbeOutcome.Completed {
        return Probe {
            status: 2,
            family: CompilerFamily.Unknown,
        };
    }
    let family = family_from_backend(coverage::classify_version(version[..]));
    if family == CompilerFamily.Unknown {
        return Probe {
            status: 2,
            family: CompilerFamily.Unknown,
        };
    }
    path_out.append(path[..]);
    return Probe {
        status: 0,
        family: family,
    };
}

fn make_gcc_wrapper_link(hfuzz_cc: const u8[:], scratch: const u8[:], out: u8[>..]&) -> bool {
    var target: u8[>..] = [];
    if filesystem::canonical(hfuzz_cc, target) != 0 {
        if hfuzz_cc.len == 0 || hfuzz_cc[0] != '/' {
            return false;
        }
        target.append(hfuzz_cc);
    }
    let bin_dir = str(scratch, "/bin");
    if staging::ensure_dir(bin_dir[..]) != 0 {
        return false;
    }
    let link = str(bin_dir, "/hfuzz-gcc");
    if staging::ensure_symlink(target[..], link[..]) != 0 {
        return false;
    }
    out.append(link[..]);
    return true;
}

fn find_hfuzz_wrapper(family: CompilerFamily, scratch: const u8[:], out: u8[>..]&) -> bool {
    if family == CompilerFamily.Gcc {
        if coverage::find_tool("hfuzz-gcc", out) {
            return true;
        }
        var raw: u8[>..] = [];
        if coverage::find_tool("hfuzz-cc", raw) {
            return make_gcc_wrapper_link(raw[..], scratch, out);
        }
        return false;
    }
    if coverage::find_tool("hfuzz-clang", out) {
        return true;
    }
    return coverage::find_tool("hfuzz-cc", out);
}

fn libfuzzer_plan(compiler: const u8[:]) -> Plan {
    var plan = Plan {
        engine: Engine.LibFuzzer,
        family: CompilerFamily.Clang,
        status: 0,
        ..
    };
    plan.compiler.append(compiler);
    return plan;
}

fn honggfuzz_plan(
    family: CompilerFamily, compiler: const u8[:], cc_path: const u8[:], hfuzz_bin: const u8[:]
) -> Plan {
    var plan = Plan {
        engine: Engine.Honggfuzz,
        family: family,
        status: 0,
        ..
    };
    plan.compiler.append(compiler);
    plan.hfuzz_cc_path.append(cc_path);
    plan.honggfuzz.append(hfuzz_bin);
    return plan;
}

fn resolve_libfuzzer(req: Request, env_cc: const u8[:]) -> Plan {
    if req.fuzz_cc.len > 0 {
        if is_hfuzz_wrapper(req.fuzz_cc) {
            return fail_plan(2,
                "--fuzz-engine libfuzzer cannot use a honggfuzz wrapper; use --fuzz-engine honggfuzz or Clang");
        }
        var path: u8[>..] = [];
        let probe = probe_compiler(req.fuzz_cc, req, path);
        if probe.status >= 128 {
            return fail_plan(probe.status, "");
        }
        if probe.family == CompilerFamily.Gcc {
            return fail_plan(2,
                "--fuzz-engine libfuzzer requires Clang, not GCC; use --fuzz-engine honggfuzz or a Clang --fuzz-cc");
        }
        if probe.status != 0 {
            return fail_plan(2, "--fuzz-engine libfuzzer requires a valid Clang --fuzz-cc");
        }
        return libfuzzer_plan(path[..]);
    }
    if env_cc.len > 0 && !is_hfuzz_wrapper(env_cc) {
        var path: u8[>..] = [];
        let probe = probe_compiler(env_cc, req, path);
        if probe.status >= 128 {
            return fail_plan(probe.status, "");
        }
        if probe.status == 0 && probe.family == CompilerFamily.Clang {
            return libfuzzer_plan(path[..]);
        }
    }
    var clang: u8[>..] = [];
    let probe = probe_compiler("clang", req, clang);
    if probe.status >= 128 {
        return fail_plan(probe.status, "");
    }
    if probe.status == 0 && probe.family == CompilerFamily.Clang {
        return libfuzzer_plan(clang[..]);
    }
    return fail_plan(2, "--fuzz-engine libfuzzer requires Clang on PATH (or pass --fuzz-cc)");
}

fn resolve_honggfuzz_wrapper_direct(
    req: Request, candidate: const u8[:], hfuzz_bin: const u8[:]
) -> Plan {
    var path: u8[>..] = [];
    if !coverage::find_tool(candidate, path) {
        return fail_plan(2, "cannot find --fuzz-cc honggfuzz wrapper on PATH");
    }
    if hfuzz_wrapper_is_gcc(path[..]) {
        return honggfuzz_plan(CompilerFamily.Gcc, path[..], "", hfuzz_bin);
    }
    var version: u8[>..] = [];
    let ran = coverage::version_text(path[..], req.project, req.scratch, req.limits, version);
    if ran.outcome == coverage::ProbeOutcome.Cancelled {
        return fail_plan(128 + ran.signal, "");
    }
    let family = if ran.outcome == coverage::ProbeOutcome.Completed
        && coverage::classify_version(version[..]) == coverage::Backend.Gcov {
            CompilerFamily.Gcc
    } else {
        CompilerFamily.Clang
    };
    return honggfuzz_plan(family, path[..], "", hfuzz_bin);
}

fn resolve_honggfuzz_auto_cc(req: Request, hfuzz_bin: const u8[:]) -> Plan {
    var wrapper: u8[>..] = [];
    if coverage::find_tool("hfuzz-clang", wrapper) {
        return honggfuzz_plan(CompilerFamily.Clang, wrapper[..], "", hfuzz_bin);
    }
    if coverage::find_tool("hfuzz-cc", wrapper) {
        var version: u8[>..] = [];
        let ran = coverage::version_text(wrapper[..], req.project, req.scratch, req.limits, version);
        if ran.outcome == coverage::ProbeOutcome.Cancelled {
            return fail_plan(128 + ran.signal, "");
        }
        if ran.outcome == coverage::ProbeOutcome.Completed {
            let family = if coverage::classify_version(version[..]) == coverage::Backend.Gcov {
                CompilerFamily.Gcc
            } else {
                CompilerFamily.Clang
            };
            return honggfuzz_plan(family, wrapper[..], "", hfuzz_bin);
        }
        var gcc: u8[>..] = [];
        let gcc_probe = probe_compiler("gcc", req, gcc);
        if gcc_probe.status >= 128 {
            return fail_plan(gcc_probe.status, "");
        }
        var linked: u8[>..] = [];
        if gcc_probe.status == 0 && gcc_probe.family == CompilerFamily.Gcc
            && make_gcc_wrapper_link(wrapper[..], req.scratch, linked) {
                return honggfuzz_plan(CompilerFamily.Gcc, linked[..], gcc[..], hfuzz_bin);
        }
    }
    if coverage::find_tool("hfuzz-gcc", wrapper) {
        return honggfuzz_plan(CompilerFamily.Gcc, wrapper[..], "", hfuzz_bin);
    }
    return fail_plan(2, "honggfuzz requires hfuzz-cc, hfuzz-clang, or hfuzz-gcc on PATH");
}

fn resolve_honggfuzz(req: Request, candidate: const u8[:]) -> Plan {
    var hfuzz_bin: u8[>..] = [];
    if !coverage::find_tool("honggfuzz", hfuzz_bin) {
        return fail_plan(2, "honggfuzz executable not found on PATH");
    }
    if candidate.len == 0 {
        return resolve_honggfuzz_auto_cc(req, hfuzz_bin[..]);
    }
    if is_hfuzz_wrapper(candidate) {
        return resolve_honggfuzz_wrapper_direct(req, candidate, hfuzz_bin[..]);
    }
    var cc_path: u8[>..] = [];
    let probe = probe_compiler(candidate, req, cc_path);
    if probe.status >= 128 {
        return fail_plan(probe.status, "");
    }
    if probe.status != 0 {
        return fail_plan(2, "cannot resolve C compiler for honggfuzz (expected Clang, GCC, or hfuzz-*)");
    }
    var wrapper: u8[>..] = [];
    if !find_hfuzz_wrapper(probe.family, req.scratch, wrapper) {
        return fail_plan(2, "honggfuzz requires hfuzz-cc, hfuzz-clang, or hfuzz-gcc on PATH");
    }
    return honggfuzz_plan(probe.family, wrapper[..], cc_path[..], hfuzz_bin[..]);
}

fn resolve_auto(req: Request, env_cc: const u8[:]) -> Plan {
    let candidate = if req.fuzz_cc.len > 0 {
        req.fuzz_cc
    } else {
        env_cc
    };
    if candidate.len > 0 {
        if is_hfuzz_wrapper(candidate) {
            return resolve_honggfuzz(req, candidate);
        }
        var cc_path: u8[>..] = [];
        let probe = probe_compiler(candidate, req, cc_path);
        if probe.status >= 128 {
            return fail_plan(probe.status, "");
        }
        if probe.status == 0 && probe.family == CompilerFamily.Clang {
            return libfuzzer_plan(cc_path[..]);
        }
        if probe.status == 0 && probe.family == CompilerFamily.Gcc {
            let plan = resolve_honggfuzz(req, candidate);
            if plan.status != 0 && plan.status < 128 {
                return fail_plan(2,
                    "GCC cannot run libFuzzer and honggfuzz/hfuzz-cc is unavailable; install honggfuzz or use Clang");
            }
            return plan;
        }
        if req.fuzz_cc.len > 0 {
            return fail_plan(2, "cannot resolve --fuzz-cc compiler (expected Clang, GCC, or hfuzz-*)");
        }
    }
    var clang: u8[>..] = [];
    let clang_probe = probe_compiler("clang", req, clang);
    if clang_probe.status >= 128 {
        return fail_plan(clang_probe.status, "");
    }
    if clang_probe.status == 0 && clang_probe.family == CompilerFamily.Clang {
        return libfuzzer_plan(clang[..]);
    }
    let hfuzz = resolve_honggfuzz(req, "");
    if hfuzz.status == 0 || hfuzz.status >= 128 {
        return hfuzz;
    }
    return fail_plan(2,
        "fuzz requires Clang (libFuzzer) or honggfuzz + hfuzz-cc on PATH (or pass --fuzz-cc / --fuzz-engine)");
}

fn resolve(req: Request) -> Plan {
    var env_cc: u8[>..] = [];
    if !env("GOOSE_CC", env_cc) {
        env_cc.clear();
    }
    if req.engine == Engine.LibFuzzer {
        return resolve_libfuzzer(req, env_cc[..]);
    }
    if req.engine == Engine.Honggfuzz {
        let candidate = if req.fuzz_cc.len > 0 {
            req.fuzz_cc
        } else {
            env_cc[..]
        };
        return resolve_honggfuzz(req, candidate);
    }
    return resolve_auto(req, env_cc[..]);
}
