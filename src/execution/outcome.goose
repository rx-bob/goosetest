// Stage classification, diagnostics, and completion bookkeeping for one target.
namespace outcome;

import os;
import std;

import src.coverage.collector;
import src.execution.command;
import src.platform.process;

fn record_stage_failure(collector: coverage::Collector&, target: command::Target, message: const u8[:]) {
    if !collector.config.enabled {
        return;
    }
    coverage::add_failure(collector, command::target_label(target), coverage::TargetStatus.Failed,
        message, "", coverage::Backend.Unknown);
}

// Once coverage::prepare succeeded, the plan knows the real compiler and backend, so a later
// stage failure (cache path or cache creation) is recorded with them instead of an empty
// identity.
fn record_cache_failure(collector: coverage::Collector&, plan: coverage::TargetPlan,
    target: command::Target, message: const u8[:]) {
    if !collector.config.enabled {
        return;
    }
    coverage::add_plan_failure(collector, plan, command::target_label(target),
        coverage::TargetStatus.Failed, message);
}

// Turn a native staging refusal into actionable guidance instead of a bare errno.
fn ephemeral_cause(error: i32) -> const u8[:] {
    if error == -17 {
        return ": the existing path is not a sentinel-owned regular file; move it aside or delete it";
    }
    if error == -62 {
        return ": the path is a symlink; ephemeral files must be regular files";
    }
    if error == -22 {
        return ": the path is a hardlink or special file; expected a single-link regular file";
    }
    if error == -24 {
        return ": too many active ephemeral files; rerun without --keep-generated";
    }
    return "";
}

fn run_end(result: process::ProcessResult, status: i32) -> coverage::RunEnd {
    if result.outcome == process::Outcome.Cancelled || status >= 128 {
        return coverage::RunEnd.Cancelled;
    }
    if result.outcome == process::Outcome.Deadline {
        return coverage::RunEnd.Deadline;
    }
    if status == 2 {
        return coverage::RunEnd.Failed;
    }
    return coverage::RunEnd.Completed;
}

fn record_completion(path: const u8[:], target: command::Target, result: i32) -> command::Result {
    if staging::completion_file(path, result) != 0 {
        write_stderr(str("ERROR: execution for target ", command::target_label(target),
            " ended without matching completion record; run incomplete.\n"));
        return command::Result {
            status: 2,
            continue_allowed: true,
        };
    }
    return command::Result {
        status: result,
        continue_allowed: true,
    };
}

fn process_clean(result: process::ProcessResult) -> bool {
    return result.outcome != process::Outcome.Cancelled && result.cleanup_error == 0 &&
    (result.pid <= 0 || result.reaped);
}

fn stage_status(result: process::ProcessResult, execution: bool) -> i32 {
    if result.outcome == process::Outcome.Cancelled {
        return (128 + result.signal)as i32;
    }
    if result.cleanup_error != 0 || (result.pid > 0 && !result.reaped) {
        return 2;
    }
    if result.outcome != process::Outcome.Exited {
        return 2;
    }
    if result.exit_code == 0 || (execution && result.exit_code == 1) {
        return result.exit_code as i32;
    }
    return 2;
}

fn diagnose(stage: const u8[:], target: command::Target, result: process::ProcessResult) {
    if result.outcome == process::Outcome.Deadline {
        write_stderr(str("ERROR: ", stage, " for target ", command::target_label(target),
            " exceeded its deadline; run incomplete.\n"));
    } else {
        write_stderr(str("ERROR: ", stage, " for target ", command::target_label(target), " failed; exit=",
            result.exit_code, " signal=", result.signal, " native_error=", result.native_error,
            " cleanup_error=", result.cleanup_error, "; run incomplete.\n"));
    }
}
