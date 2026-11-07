// Independent test-only observers; production process externs remain canonical.
namespace process_support;

extern fn reaped(pid: i64) -> i32 = "gt_test_process_reaped";

extern fn begin() -> i32 = "gt_test_process_begin";

extern fn end() -> i32 = "gt_test_process_end";

extern fn home_save() -> i32 = "gt_test_process_home_save";

extern fn home_unchanged() -> i32 = "gt_test_process_home_unchanged";
