// Honggfuzz persistent-mode seed synchronization, command construction, and result classification.
namespace fuzz_honggfuzz;

import os;
import std;

import src.arguments;
import src.platform.filesystem;
import src.platform.process;
import src.platform.staging;

let CRASH_EXIT_CODE: i32 = 77;
let MAX_SEED_BYTES: i64 = 1048576;

struct RunPaths {
    binary: const u8[:],
    corpus: const u8[:],
    artifacts: const u8[:],
    work: const u8[:],
    report: const u8[:],
    seed_dir: const u8[:],
}
struct ArgStorage {
    time_text: u8[>..]&,
    runs_text: u8[>..]&,
}

fn resolve_user_dir(project: const u8[:], path: const u8[:], out: u8[>..]&) -> bool {
    if path.len == 0 {
        return false;
    }
    if path[0] == '/' {
        out.append(path);
        return true;
    }
    var canonical: u8[>..] = [];
    if filesystem::canonical(project, canonical) != 0 {
        return false;
    }
    out.append(str(canonical, "/", path));
    return true;
}

fn copy_one_seed(dir_fd: i32, name: const u8[:], dest_dir: const u8[:]) -> i32 {
    if name.len == 0 || name[0] == '.' {
        return 0;
    }
    let dest = str(dest_dir, "/", name);
    if file_exists(dest) {
        return 0;
    }
    var data: u8[>..] = [];
    let status = filesystem::read(dir_fd, name, data, MAX_SEED_BYTES);
    if status != 0 {
        return -1;
    }
    if !write_file_atomic(dest[..], data[..]) {
        return -1;
    }
    return 0;
}

fn open_relative_dir(project: const u8[:], relative: const u8[:]) -> i64 {
    if relative.len == 0 {
        return -1;
    }
    let root_fd = filesystem::open_root(project);
    if root_fd < 0 {
        return -1;
    }
    var handle: i64 = -1;
    var cur_fd: i32 = root_fd;
    var start: i64 = 0;
    while start < relative.len {
        var end = start;
        while end < relative.len && relative[end] != '/' {
            end += 1;
        }
        let segment = relative[start..end];
        let next_handle = if segment.len > 0 {
            filesystem::open_directory(cur_fd, segment)
        } else {
            -1
        };
        if handle >= 0 {
            filesystem::close_directory(handle);
        } else {
            filesystem::close_project(root_fd);
        }
        if next_handle < 0 {
            return -1;
        }
        handle = next_handle;
        cur_fd = filesystem::directory_fd(handle);
        start = end + 1;
    }
    if handle < 0 {
        filesystem::close_project(root_fd);
    }
    return handle;
}

fn has_seed_dir(project: const u8[:], seed_dir: const u8[:]) -> bool {
    let handle = open_relative_dir(project, seed_dir);
    if handle < 0 {
        return false;
    }
    filesystem::close_directory(handle);
    return true;
}

fn sync_seeds(project: const u8[:], seed_dir: const u8[:], corpus: const u8[:]) -> i32 {
    if seed_dir.len == 0 {
        return 0;
    }
    let handle = open_relative_dir(project, seed_dir);
    if handle < 0 {
        return 0;
    }
    var dest_dir: u8[>..] = [];
    if !resolve_user_dir(project, corpus, dest_dir) {
        filesystem::close_directory(handle);
        return -1;
    }
    let dir_fd = filesystem::directory_fd(handle);
    var status: i32 = 0;
    while status == 0 {
        var name: u8[>..] = [];
        let entry_kind = filesystem::next(handle, name);
        if entry_kind == 0 {
            break;
        }
        if entry_kind < 0 {
            status = -1;
            break;
        }
        if entry_kind == filesystem::FILE {
            status = copy_one_seed(dir_fd, name[..], dest_dir[..]);
        }
    }
    filesystem::close_directory(handle);
    return status;
}

fn build_argv(
    out: const u8[:][>..]&, options: arguments::Options&, honggfuzz_bin: const u8[:],
    paths: RunPaths, storage: ArgStorage
) {
    out.push(honggfuzz_bin);
    out.push("-P");
    out.push("-v");
    out.push("-W");
    out.push(paths.work);
    out.push("-i");
    out.push(paths.corpus);
    out.push("--crashdir");
    out.push(paths.artifacts);
    out.push("--report");
    out.push(paths.report);
    out.push("--exit_upon_crash");
    out.push("--exit_code_upon_crash");
    out.push("77");
    if options.fuzz_time_seconds > 0 {
        storage.time_text.append(str(options.fuzz_time_seconds));
        out.push("--run_time");
        out.push(storage.time_text[..]);
    }
    if options.fuzz_runs > 0 {
        storage.runs_text.append(str(options.fuzz_runs));
        out.push("-N");
        out.push(storage.runs_text[..]);
    }
    out.push("--");
    out.push(paths.binary);
}

fn classify_run(
    ran: process::ProcessResult, identity: const u8[:], artifacts: const u8[:]
) -> i32 {
    if ran.outcome == process::Outcome.Exited && ran.exit_code == 0 {
        write_stdout(str("PASS FUZZ ", identity, "\n"));
        return 0;
    }
    if ran.outcome == process::Outcome.Cancelled {
        return 128 + (ran.signal as i32);
    }
    if ran.outcome == process::Outcome.Exited && ran.exit_code == CRASH_EXIT_CODE {
        write_stderr(str("FAIL FUZZ ", identity,
            ": crash or assertion failure found; artifacts in ", artifacts, "\n"));
        return 1;
    }
    if ran.outcome == process::Outcome.Deadline {
        write_stderr(str("ERROR: fuzz execution for ", identity, " exceeded deadline.\n"));
        return 2;
    }
    write_stderr(str("ERROR: honggfuzz execution failed for ", identity, "\n"));
    return 2;
}

fn run(
    options: arguments::Options&, honggfuzz_bin: const u8[:], identity: const u8[:],
    paths: RunPaths, deadline_sec: i64
) -> i32 {
    if staging::ensure_dir(paths.work) != 0 {
        write_stderr("ERROR: cannot create honggfuzz work directory.\n");
        return 2;
    }
    if sync_seeds(options.project, paths.seed_dir, paths.corpus) != 0 {
        write_stderr("ERROR: cannot copy fuzz seeds into honggfuzz corpus directory.\n");
        return 2;
    }
    var argv: const u8[:][>..] = [];
    var time_text: u8[>..] = [];
    var runs_text: u8[>..] = [];
    build_argv(argv, options, honggfuzz_bin, paths, ArgStorage {
        time_text: time_text,
        runs_text: runs_text,
    });
    var empty_env: const u8[:][>..] = [];
    let limits = process::Limits {
        deadline_ms: deadline_sec * 1000,
        ..
    };
    let ran = process::run_with_environment(argv, options.project, "", empty_env[..], limits);
    return classify_run(ran, identity, paths.artifacts);
}
