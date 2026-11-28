// Locked artifact ownership. Single-threaded CLI keeps one prepared generation at a time.
namespace staging;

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
