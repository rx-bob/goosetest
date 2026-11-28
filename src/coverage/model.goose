// Provider-neutral function coverage; percentages truncate toward zero; generated_at is Unix seconds.
namespace coverage;

import std;

struct Limits {
    max_files: i64 = 65536,
    max_functions: i64 = 65536,
    max_name_bytes: i64 = 4096,
    max_warnings: i64 = 1024,
    max_json_bytes: i64 = 8388608,
}
enum Accuracy {
    Exact,
    Approximate,
    Mixed
}
enum Backend {
    Llvm,
    Gcov,
    Unknown
}
enum TargetStatus {
    Complete,
    Incomplete,
    Failed,
    NotRun
}
enum Error {
    None,
    InvalidLimits,
    InvalidSchemaVersion,
    NegativeCount,
    CoveredExceedsFunctions,
    CoveredMismatch,
    FileLimit,
    FunctionLimit,
    NameLimit,
    WarningLimit,
    OutputLimit,
}
struct Summary {
    functions: i64 = 0,
    covered: i64 = 0,
    hits: i64 = 0,
}
struct FunctionCoverage {
    qualified_name: const u8[:] = "",
    line: i64 = 0,
    hits: i64 = 0,
    covered: bool = false,
}
struct FileCoverage {
    path: const u8[:] = "",
    summary: Summary = Summary {
        ..
    },
    functions: const FunctionCoverage[:],
}
struct Warning {
    code: const u8[:] = "",
    target: const u8[:] = "",
    message: const u8[:] = "",
}
struct TargetCoverage {
    name: const u8[:] = "",
    profile: const u8[:] = "",
    compiler: const u8[:] = "",
    backend: Backend = Backend.Unknown,
    accuracy: Accuracy = Accuracy.Exact,
    status: TargetStatus = TargetStatus.NotRun,
    error: const u8[:] = "",
    files: const FileCoverage[:],
    summary: Summary = Summary {
        ..
    },
}
struct Report {
    schema_version: i64 = 1,
    tool: const u8[:] = "",
    generated_at: i64 = 0,
    project: const u8[:] = "",
    profile: const u8[:] = "",
    suite: const u8[:] = "",
    filtered: bool = false,
    filter: const u8[:] = "",
    fail_fast: bool = false,
    incomplete: bool = false,
    accuracy: Accuracy = Accuracy.Exact,
    warnings: const Warning[:],
    summary: Summary = Summary {
        ..
    },
    targets: const TargetCoverage[:],
    files: const FileCoverage[:],
}

fn accuracy_text(value: Accuracy) -> const u8[:] {
    match value {
        Exact => {
            return "exact";
        },
        Approximate => {
            return "approximate";
        },
        Mixed => {
            return "mixed";
        },
    }
}

fn backend_text(value: Backend) -> const u8[:] {
    match value {
        Llvm => {
            return "llvm";
        },
        Gcov => {
            return "gcov";
        },
        Unknown => {
            return "unknown";
        },
    }
}

fn status_text(value: TargetStatus) -> const u8[:] {
    match value {
        Complete => {
            return "complete";
        },
        Incomplete => {
            return "incomplete";
        },
        Failed => {
            return "failed";
        },
        NotRun => {
            return "not_run";
        },
    }
}

fn model_error_text(value: Error) -> const u8[:] {
    match value {
        None => {
            return "";
        },
        InvalidLimits => {
            return "coverage limits must be nonnegative";
        },
        InvalidSchemaVersion => {
            return "coverage schema version must be 1";
        },
        NegativeCount => {
            return "coverage counts and declaration lines must be nonnegative";
        },
        CoveredExceedsFunctions => {
            return "coverage summary covered count exceeds function count";
        },
        CoveredMismatch => {
            return "coverage function covered flag disagrees with its hit count";
        },
        FileLimit => {
            return "coverage file count exceeds the configured limit";
        },
        FunctionLimit => {
            return "coverage function count exceeds the configured limit";
        },
        NameLimit => {
            return "coverage name exceeds the configured byte limit";
        },
        WarningLimit => {
            return "coverage warning count exceeds the configured limit";
        },
        OutputLimit => {
            return "coverage JSON output exceeds the configured byte limit";
        },
    }
}

fn compare_bytes(left: const u8[:], right: const u8[:]) -> i32 {
    var index: i64 = 0;
    while index < left.len && index < right.len {
        if left[index] < right[index] {
            return -1;
        }
        if left[index] > right[index] {
            return 1;
        }
        index += 1;
    }
    if left.len < right.len {
        return -1;
    }
    if left.len > right.len {
        return 1;
    }
    return 0;
}

fn file_less(left: FileCoverage, right: FileCoverage) -> bool {
    return compare_bytes(left.path, right.path) < 0;
}

fn function_less(left: FunctionCoverage, right: FunctionCoverage) -> bool {
    let names = compare_bytes(left.qualified_name, right.qualified_name);
    if names != 0 {
        return names < 0;
    }
    return left.line < right.line;
}

fn target_less(left: TargetCoverage, right: TargetCoverage) -> bool {
    return compare_bytes(left.name, right.name) < 0;
}

fn sort_files(files: FileCoverage[>..]&) {
    sort(files) {
        left,
        right => file_less(left, right)
    };
}

fn sort_functions(functions: FunctionCoverage[>..]&) {
    sort(functions) {
        left,
        right => function_less(left, right)
    };
}

fn sort_targets(targets: TargetCoverage[>..]&) {
    sort(targets) {
        left,
        right => target_less(left, right)
    };
}

fn summarize(functions: const FunctionCoverage[:]) -> Summary {
    var summary = Summary {
    };
    for entry in functions {
        summary.functions += 1;
        summary.hits += entry.hits;
        if entry.hits > 0 {
            summary.covered += 1;
        }
    }
    return summary;
}

fn summarize_files(files: const FileCoverage[:]) -> Summary {
    var summary = Summary {
    };
    for file in files {
        summary.functions += file.summary.functions;
        summary.covered += file.summary.covered;
        summary.hits += file.summary.hits;
    }
    return summary;
}

fn percent_hundredths(covered: i64, functions: i64) -> i64 {
    if functions <= 0 || covered <= 0 {
        return 0;
    }
    if covered >= functions {
        return 10000;
    }
    return (covered * 10000) / functions;
}

fn percent_text(covered: i64, functions: i64) -> u8[>..] {
    let scaled = percent_hundredths(covered, functions);
    var text: u8[>..] = [];
    format_int(text, scaled / 100, 10, 1, ' ');
    text.push('.');
    format_int(text, scaled % 100, 10, 2, '0');
    return text;
}

fn validate_limits(limits: Limits) -> Error {
    if limits.max_files < 0 || limits.max_functions < 0 || limits.max_name_bytes < 0
        || limits.max_warnings < 0 || limits.max_json_bytes < 0 {
        return Error.InvalidLimits;
    }
    return Error.None;
}

fn validate_summary(summary: Summary) -> Error {
    if summary.functions < 0 || summary.covered < 0 || summary.hits < 0 {
        return Error.NegativeCount;
    }
    if summary.covered > summary.functions {
        return Error.CoveredExceedsFunctions;
    }
    return Error.None;
}

fn validate_function(entry: FunctionCoverage, limits: Limits) -> Error {
    if entry.qualified_name.len > limits.max_name_bytes {
        return Error.NameLimit;
    }
    if entry.line < 0 || entry.hits < 0 {
        return Error.NegativeCount;
    }
    if entry.covered != (entry.hits > 0) {
        return Error.CoveredMismatch;
    }
    return Error.None;
}

fn validate_file(file: FileCoverage, limits: Limits) -> Error {
    if file.path.len > limits.max_name_bytes {
        return Error.NameLimit;
    }
    if file.functions.len > limits.max_functions {
        return Error.FunctionLimit;
    }
    let summary_error = validate_summary(file.summary);
    if summary_error != Error.None {
        return summary_error;
    }
    for entry in file.functions {
        let function_error = validate_function(entry, limits);
        if function_error != Error.None {
            return function_error;
        }
    }
    return Error.None;
}

fn validate_target(target: TargetCoverage, limits: Limits) -> Error {
    if target.name.len > limits.max_name_bytes || target.profile.len > limits.max_name_bytes
        || target.compiler.len > limits.max_name_bytes || target.error.len > limits.max_name_bytes {
        return Error.NameLimit;
    }
    if target.files.len > limits.max_files {
        return Error.FileLimit;
    }
    let summary_error = validate_summary(target.summary);
    if summary_error != Error.None {
        return summary_error;
    }
    for file in target.files {
        let file_error = validate_file(file, limits);
        if file_error != Error.None {
            return file_error;
        }
    }
    return Error.None;
}

fn validate_warnings(warnings: const Warning[:], limits: Limits) -> Error {
    if warnings.len > limits.max_warnings {
        return Error.WarningLimit;
    }
    for warning in warnings {
        if warning.code.len > limits.max_name_bytes || warning.target.len > limits.max_name_bytes
            || warning.message.len > limits.max_name_bytes {
            return Error.NameLimit;
        }
    }
    return Error.None;
}

fn validate(report: const Report&, limits: Limits = Limits {
    }) -> Error {
    let limit_error = validate_limits(limits);
    if limit_error != Error.None {
        return limit_error;
    }
    if report.schema_version != 1 {
        return Error.InvalidSchemaVersion;
    }
    if report.tool.len > limits.max_name_bytes || report.project.len > limits.max_name_bytes
        || report.profile.len > limits.max_name_bytes || report.suite.len > limits.max_name_bytes
        || report.filter.len > limits.max_name_bytes {
        return Error.NameLimit;
    }
    if report.files.len > limits.max_files {
        return Error.FileLimit;
    }
    let summary_error = validate_summary(report.summary);
    if summary_error != Error.None {
        return summary_error;
    }
    let warning_error = validate_warnings(report.warnings, limits);
    if warning_error != Error.None {
        return warning_error;
    }
    for file in report.files {
        let file_error = validate_file(file, limits);
        if file_error != Error.None {
            return file_error;
        }
    }
    for target in report.targets {
        let target_error = validate_target(target, limits);
        if target_error != Error.None {
            return target_error;
        }
    }
    return Error.None;
}

fn check_output_bytes(limits: Limits, bytes: i64) -> Error {
    let limit_error = validate_limits(limits);
    if limit_error != Error.None {
        return limit_error;
    }
    if bytes < 0 {
        return Error.NegativeCount;
    }
    if bytes > limits.max_json_bytes {
        return Error.OutputLimit;
    }
    return Error.None;
}
