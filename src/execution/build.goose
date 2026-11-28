// Compiler argv is built as literal arguments and never interpreted by a shell.
namespace build;

import src.arguments;

struct Config {
    offline: bool = false,
    cc: const u8[:] = "",
}

fn append_arguments(argv: const u8[:][>..]&, compiler: u8[:], entry: u8[:], destination: u8[:],
    profile: arguments::Profile, config: Config = Config {
        ..
    }) {
    assert(argv.len == 0);
    argv.push(compiler);
    argv.push("build");
    argv.push(entry);
    if profile == arguments::Profile.Debug {
        argv.push("-O0");
        argv.push("--debug");
    } else {
        argv.push("-O2");
    }
    if config.offline {
        argv.push("--offline");
    }
    if config.cc.len > 0 {
        argv.push("--cc");
        argv.push(config.cc);
    }
    argv.push("-o");
    argv.push(destination);
}

// Persistent compiler caches live under <workspace>/goose_home/<target>/<profile>[-coverage].
// The coverage segment keeps instrumented and plain objects in separate partitions.
fn cache_home(path: u8[>..]&, workspace: u8[:], target: u8[:], profile: arguments::Profile,
    coverage: bool) -> bool {
    assert(path.len == 0);
    if workspace.len == 0 || workspace[0] != '/' {
        return false;
    }
    let mode: const u8[:] = if profile == arguments::Profile.Debug {
        "debug"
    } else {
        "optimized"
    };
    let mode_suffix: const u8[:] = if coverage {
        "-coverage"
    } else {
        ""
    };
    let suffix = "/goose_home/".len + target.len + 1 + mode.len + mode_suffix.len;
    if workspace.len > 4095 - suffix {
        return false;
    }
    path.append(workspace);
    path.append("/goose_home/");
    path.append(target);
    path.push('/');
    path.append(mode);
    path.append(mode_suffix);
    return true;
}
