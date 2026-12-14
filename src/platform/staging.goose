// Workspace cache, exclusive project lock, and sentinel-owned ephemeral root staging.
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
extern fn write_ephemeral_native(project: i32, name: const u8[:], data: const u8[:]) -> i32
    = "gt_stage_write_ephemeral";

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

// Distinguish another run's lock (EWOULDBLOCK) from a staging defect, so an aborted second
// run never replaces the artifacts the active run owns.
extern fn contended_native(error: i32) -> i32 = "gt_stage_contended";

fn contended(error: i32) -> bool {
    return contended_native(error) != 0;
}

// Create an absolute directory path and any missing parent components.
extern fn ensure_dir_native(path: const u8[:]) -> i32 = "gt_stage_ensure_dir";

fn ensure_dir(path: const u8[:]) -> i32 {
    return ensure_dir_native(path);
}

// Create or replace a symlink at link_path pointing to target (both absolute).
extern fn ensure_symlink_native(target: const u8[:], link_path: const u8[:]) -> i32 = "gt_stage_symlink";

fn ensure_symlink(target: const u8[:], link_path: const u8[:]) -> i32 {
    return ensure_symlink_native(target, link_path);
}
