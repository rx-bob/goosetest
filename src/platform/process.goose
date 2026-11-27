// Canonical synchronous process boundary for the single-threaded POSIX CLI.
namespace process;

enum Outcome {
    Exited,
    LaunchFailed,
    Signaled,
    Cancelled,
    Deadline,
    SystemError,
    InvalidInput
}
struct ProcessResult {
    outcome: Outcome = Outcome.InvalidInput,
    exit_code: i64 = -1,
    signal: i64 = 0,
    native_error: i64 = 0,
    pid: i64 = 0,
    reaped: bool = false,
    cleanup_error: i64 = 0,
}
struct Limits {
    deadline_ms: i64 = 120000,
    grace_ms: i64 = 1000,
}
struct NativeResult {
    kind: i64 = 6,
    exit_code: i64 = -1,
    signal: i64 = 0,
    error: i64 = 0,
    pid: i64 = 0,
    reaped: i64 = 0,
    cleanup_error: i64 = 0,
}

extern fn native_run(
    argv: const u8[:], cwd: const u8[:], goose_home: const u8[:], deadline_ms: i64, grace_ms: i64,
    result: NativeResult&
) = "gt_process_run";

extern fn native_run_env(
    argv: const u8[:], cwd: const u8[:], extras: const u8[:], deadline_ms: i64, grace_ms: i64,
    result: NativeResult&
) = "gt_process_run_env";

fn run(argv: const u8[:][:], cwd: u8[:], limits: Limits = Limits {
    }) -> ProcessResult {
    let empty: const u8[:][0] = [];
    return run_extended(argv, cwd, "", empty, "", limits);
}

fn run_with_goose_home(argv: const u8[:][:], cwd: u8[:], goose_home: u8[:], limits: Limits = Limits {
    }) -> ProcessResult {
    let empty: const u8[:][0] = [];
    return run_extended(argv, cwd, goose_home, empty, "", limits);
}

fn run_with_environment(argv: const u8[:][:], cwd: u8[:], goose_home: u8[:],
    environment: const u8[:][:], limits: Limits = Limits {
    }) -> ProcessResult {
    return run_extended(argv, cwd, goose_home, environment, "", limits);
}

fn run_to_file(argv: const u8[:][:], cwd: u8[:], output: u8[:], limits: Limits = Limits {
    }) -> ProcessResult {
    let empty: const u8[:][0] = [];
    return run_extended(argv, cwd, "", empty, output, limits);
}

fn run_extended(argv: const u8[:][:], cwd: u8[:], goose_home: u8[:],
    environment: const u8[:][:], output: u8[:], limits: Limits) -> ProcessResult {
    if output.len > 4096 || environment.len > 64
        || limits.deadline_ms <= 0 || limits.deadline_ms > 86400000
        || limits.grace_ms < 0 || limits.grace_ms > 60000 {
        return ProcessResult {
        };
    }
    var packed: u8[>..] = [];
    if !pack_arguments(argv, cwd, goose_home, packed) {
        return ProcessResult {
        };
    }
    var combined: const u8[:][>..] = [];
    var home_entry: u8[>..] = [];
    if goose_home.len > 0 {
        home_entry.append("GOOSE_HOME=");
        home_entry.append(goose_home);
        combined.push(home_entry[..]);
    }
    for entry in environment {
        combined.push(entry);
    }
    if combined.len > 64 {
        return ProcessResult {
        };
    }
    var packed_environment: u8[>..] = [];
    if !pack_environment(combined, packed_environment) {
        return ProcessResult {
        };
    }
    var extras: u8[>..] = [];
    let environment_length = packed_environment.len;
    for shift in[0, 8, 16, 24, 32, 40, 48, 56] {
        extras.push(((environment_length >> shift) & 255)as u8);
    }
    extras.append(packed_environment);
    extras.append(output);
    var native = NativeResult {
    };
    native_run_env(packed, cwd, extras[..], limits.deadline_ms, limits.grace_ms, native);
    return decode(native);
}

fn pack_arguments(argv: const u8[:][:], cwd: u8[:], goose_home: u8[:], packed: u8[>..]&) -> bool {
    if argv.len == 0 || argv.len > 256 || cwd.len == 0 || cwd.len > 4096 || goose_home.len > 4095 {
        return false;
    }
    for value,
    index in argv {
        if (index == 0 && value.len == 0) || value.len >= 65536 - packed.len {
            return false;
        }
        for byte in value {
            if byte == 0 {
                return false;
            }
        }
        packed.append(value);
        packed.push(0);
    }
    for byte in cwd {
        if byte == 0 {
            return false;
        }
    }
    for byte in goose_home {
        if byte == 0 {
            return false;
        }
    }
    return true;
}

fn pack_environment(environment: const u8[:][:], packed: u8[>..]&) -> bool {
    var lengths: i64[>..] = [];
    for index in 0..environment.len {
        let entry = environment[index];
        var equals_at = -1;
        for byte,
        position in entry {
            if byte == 0 || (position == 0 && byte == '=') {
                return false;
            }
            if byte == '=' && equals_at < 0 {
                equals_at = position;
            }
        }
        if equals_at <= 0 || entry.len >= 65536 - packed.len {
            return false;
        }
        for prior in 0..lengths.len {
            if lengths[prior] == equals_at && environment[prior][0..equals_at] == entry[0..equals_at] {
                return false;
            }
        }
        lengths.push(equals_at);
        packed.append(entry);
        packed.push(0);
    }
    return true;
}

fn decode(native: NativeResult) -> ProcessResult {
    var outcome = Outcome.SystemError;
    if native.kind == 0 {
        outcome = Outcome.Exited;
    } else if native.kind == 1 {
        outcome = Outcome.LaunchFailed;
    } else if native.kind == 2 {
        outcome = Outcome.Signaled;
    } else if native.kind == 3 {
        outcome = Outcome.Cancelled;
    } else if native.kind == 4 {
        outcome = Outcome.Deadline;
    } else if native.kind == 6 {
        outcome = Outcome.InvalidInput;
    }
    return ProcessResult {
        outcome: outcome,
        exit_code: native.exit_code,
        signal: native.signal,
        native_error: native.error,
        pid: native.pid,
        reaped: native.reaped != 0,
        cleanup_error: native.cleanup_error,
    };
}
