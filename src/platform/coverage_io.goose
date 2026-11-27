// Coverage report file boundary. Relative paths resolve under the project; absolute paths are allowed.
namespace coverage_io;

extern fn write(project: const u8[:], path: const u8[:], bytes: const u8[:]) -> i32 = "gt_coverage_write";

extern fn self_path(out: u8[>..]&) -> i32 = "gt_self_path";

extern fn append_log(log: const u8[:], path: const u8[:]) -> i32 = "gt_coverage_append_log";

extern fn execute(packed: const u8[:]) -> i32 = "gt_coverage_exec";

extern fn read_chunk(path: const u8[:], offset: i64, out: u8[>..]&, budget: i64) -> i64 = "gt_coverage_read_chunk";
