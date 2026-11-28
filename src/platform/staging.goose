// Locked artifact ownership. Single-threaded CLI keeps one prepared generation at a time.
namespace staging;

// Resolve the per-project workspace cache and acquire its exclusive nonblocking lock.
// The base resolves as --cache-root, GOOSETEST_CACHE, XDG_CACHE_HOME/goosetest, HOME/.cache.
// On success appends "<base>/<sha256(realpath(project))>" and returns the lock descriptor.
extern fn workspace_native(project: const u8[:], base: const u8[:], out: u8[>..]&) -> i32 = "gt_stage_workspace";

fn workspace(project: u8[:], base: u8[:], out: u8[>..]&) -> i32 {
    return workspace_native(project, base, out);
}

// Prepare <workspace>/<target>/ and <workspace>/goose_home/<target>/<profile>[-coverage]/.
extern fn prepare_dirs_native(workspace: const u8[:], target: const u8[:], profile: const u8[:],
    coverage: i32) -> i32 = "gt_stage_prepare_dirs";

fn prepare_dirs(workspace: const u8[:], target: const u8[:], profile: const u8[:], coverage: bool) -> i32 {
    return prepare_dirs_native(workspace, target, profile, if coverage {
            1
        } else {
            0
        });
}

// Atomically replace a sentinel-owned ephemeral root file in the project directory.
extern fn write_ephemeral_native(project: i32, name: const u8[:], data: const u8[:]) -> i32 = "gt_stage_write_ephemeral";

fn write_ephemeral(project: i32, name: const u8[:], data: const u8[:]) -> i32 {
    return write_ephemeral_native(project, name, data);
}

// Remove a sentinel-owned ephemeral root file; user files, links and directories are refused.
extern fn unlink_ephemeral_native(project: i32, name: const u8[:]) -> i32 = "gt_stage_unlink_ephemeral";

fn unlink_ephemeral(project: i32, name: const u8[:]) -> i32 {
    return unlink_ephemeral_native(project, name);
}

// --keep-generated retains the pair, so signal and explicit cleanup must leave it alone.
extern fn keep_ephemeral_native() = "gt_stage_ephemeral_keep";

fn keep_ephemeral() {
    keep_ephemeral_native();
}

// Remove one stale cache artifact (binary or completion record) before compiling.
extern fn reset_file_native(directory: i32, name: const u8[:]) -> i32 = "gt_stage_reset_file";

fn reset_file(directory: i32, name: const u8[:]) -> i32 {
    return reset_file_native(directory, name);
}

// Requires exact completion bytes at a cache path: expected status digit followed by newline.
extern fn completion_file_native(path: const u8[:], expected: i32) -> i32 = "gt_stage_completion_file";

fn completion_file(path: const u8[:], expected: i32) -> i32 {
    return completion_file_native(path, expected);
}

// Returns an exclusively locked directory descriptor or negative POSIX errno. Close via filesystem.
extern fn create_native(project: const u8[:], entry: const u8[:]) -> i32 = "gt_stage_create";

// Ensure compiler cache components exist without shelling out or changing process cwd.
extern fn cache_prepare_native(project: const u8[:], path: const u8[:]) -> i32 = "gt_stage_cache_prepare";

fn cache_prepare(project: const u8[:], path: const u8[:]) -> i32 {
    return cache_prepare_native(project, path);
}

fn create(project: const u8[:], entry: const u8[:] = "goosetest_root.goose") -> i32 {
    return create_native(project, entry);
}

// Distinguish another run's lock (EWOULDBLOCK) from a staging defect, so an aborted second
// run never replaces the document the active run owns.
extern fn contended_native(error: i32) -> i32 = "gt_stage_contended";

fn contended(error: i32) -> bool {
    return contended_native(error) != 0;
}

// Validate another authored entry while retaining the invocation's project lock.
extern fn verify_entry_native(fd: i32, entry: const u8[:]) -> i32 = "gt_stage_verify_entry";

fn verify_entry(fd: i32, entry: const u8[:]) -> i32 {
    return verify_entry_native(fd, entry);
}

// Claim a bounded newline-delimited list before writes; interrupted claims remain recoverable.
extern fn prepare(fd: i32, names: const u8[:]) -> i32 = "gt_stage_prepare";

// Atomic compare/write, at most 67108864 source bytes; name must have been prepared.
extern fn write(fd: i32, name: const u8[:], data: const u8[:]) -> i32 = "gt_stage_write";

// Prune only previously claimed files absent from the new list, then commit the list.
extern fn finish(fd: i32, names: const u8[:]) -> i32 = "gt_stage_finish";

// Remove owned binary/completion before building, so old success can never be reused.
extern fn reset_native(fd: i32, binary: const u8[:], completion: const u8[:]) -> i32 = "gt_stage_reset";

fn reset(fd: i32, binary: const u8[:] = "tests", completion: const u8[:] = "completion") -> i32 {
    return reset_native(fd, binary, completion);
}

// Requires exact completion bytes: expected status digit followed by newline.
extern fn completion_native(fd: i32, path: const u8[:], expected: i32) -> i32 = "gt_stage_completion";

fn completion(fd: i32, expected: i32) -> i32 {
    return completion_native(fd, "completion", expected);
}

fn completion_at(fd: i32, path: const u8[:], expected: i32) -> i32 {
    return completion_native(fd, path, expected);
}
