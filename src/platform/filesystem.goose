// Canonical read-only native declarations. Negative results preserve POSIX errno.
namespace filesystem;

let FILE = 1;
let DIRECTORY = 2;
let SYMLINK = 3;
let OTHER = 4;
let READ_LIMIT = -1000001;

extern fn open_project(path: const u8[:]) -> i32 = "gt_fs_open_project";

// Project roots alone may be symlinks; child lookups remain O_NOFOLLOW.
extern fn open_root(path: const u8[:]) -> i32 = "gt_fs_open_root";

extern fn close_project(fd: i32) -> i32 = "gt_fs_close_project";

extern fn kind(fd: i32, name: const u8[:]) -> i32 = "gt_fs_kind";

// Directory handles own one descriptor and must be closed exactly once.
extern fn open_directory(parent: i32, name: const u8[:]) -> i64 = "gt_fs_open_directory";

extern fn directory_fd(handle: i64) -> i32 = "gt_fs_directory_fd";

// Appends one raw name; 0 means EOF, positive means kind, negative means error.
extern fn next(handle: i64, name: u8[>..]&) -> i32 = "gt_fs_next";

extern fn close_directory(handle: i64) -> i32 = "gt_fs_close_directory";

// Appends at most budget bytes. Callers discard scratch on any nonzero result.
extern fn read(parent: i32, name: const u8[:], out: u8[>..]&, budget: i64) -> i32 = "gt_fs_read";

extern fn missing(result: i32) -> i32 = "gt_fs_missing";

// Appends the canonical absolute path of the running executable; negative POSIX errno on
// failure. The path is resolved once by realpath, so callers walk real parent directories.
extern fn executable_path(out: u8[>..]&) -> i32 = "gt_fs_executable_path";

extern fn canonical_native(path: const u8[:], out: u8[>..]&) -> i32 = "gt_fs_canonical";

fn canonical(path: u8[:], out: u8[>..]&) -> i32 {
    return canonical_native(path, out);
}
