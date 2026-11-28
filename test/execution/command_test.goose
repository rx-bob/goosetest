// Stage policy distinguishes assertion failures from incomplete process outcomes.
namespace command_test;

import goosetest;
import src.coverage.collector;
import src.execution.command;
import src.platform.process;

fn test_normal_status(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        pid: 42,
        reaped: true,
        ..
    };
    assert(command::stage_status(result, false) == 0);
    assert(command::stage_status(result, true) == 0);
    result.exit_code = 1;
    assert(command::stage_status(result, false) == 2);
    assert(command::stage_status(result, true) == 1);
    for code in[2, 7, 127, 255] {
        result.exit_code = code;
        assert(command::stage_status(result, false) == 2);
        assert(command::stage_status(result, true) == 2);
    }
}

fn test_incomplete_outcomes(outer: goosetest::Test&) {
    for outcome in[process::Outcome.LaunchFailed, process::Outcome.Signaled, process::Outcome.Deadline,
        process::Outcome.SystemError, process::Outcome.InvalidInput] {
        let result = process::ProcessResult {
            outcome: outcome,
            exit_code: 0,
            ..
        };
        assert(command::stage_status(result, false) == 2);
        assert(command::stage_status(result, true) == 2);
    }
}

fn test_cleanup_errors(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        pid: 42,
        reaped: true,
        cleanup_error: 5,
        ..
    };
    assert(command::stage_status(result, true) == 2);
    result.cleanup_error = 0;
    result.reaped = false;
    assert(command::stage_status(result, true) == 2);
}

fn test_cancellation(outer: goosetest::Test&) {
    for signal in[2, 15] {
        let result = process::ProcessResult {
            outcome: process::Outcome.Cancelled,
            signal: signal,
            exit_code: 0,
            pid: 42,
            reaped: true,
            ..
        };
        assert(command::stage_status(result, false) == 128 + signal);
        assert(command::stage_status(result, true) == 128 + signal);
    }
}

fn test_continue_requires_cleanup_and_reaping(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        pid: 42,
        reaped: true,
        ..
    };
    assert(command::process_clean(result));
    result.cleanup_error = 5;
    assert(!command::process_clean(result));
    result.cleanup_error = 0;
    result.reaped = false;
    assert(!command::process_clean(result));
    result.outcome = process::Outcome.Cancelled;
    result.reaped = true;
    assert(!command::process_clean(result));
}

// The coverage run-end classification follows the final CLI status so a partial report
// never claims a complete run.
fn test_run_end_classification(outer: goosetest::Test&) {
    var result = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        pid: 42,
        reaped: true,
        ..
    };
    assert(command::run_end(result, 0) == coverage::RunEnd.Completed);
    assert(command::run_end(result, 1) == coverage::RunEnd.Completed);
    assert(command::run_end(result, 2) == coverage::RunEnd.Failed);
    result.outcome = process::Outcome.Deadline;
    assert(command::run_end(result, 2) == coverage::RunEnd.Deadline);
    result.outcome = process::Outcome.Cancelled;
    result.signal = 2;
    assert(command::run_end(result, 130) == coverage::RunEnd.Cancelled);
    result.outcome = process::Outcome.Exited;
    assert(command::run_end(result, 130) == coverage::RunEnd.Cancelled);
}
