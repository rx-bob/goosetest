// Coverage report file boundary. Relative paths resolve under the project; absolute paths are allowed.
namespace coverage_io;

extern fn write(project: const u8[:], path: const u8[:], bytes: const u8[:]) -> i32 = "gt_coverage_write";
