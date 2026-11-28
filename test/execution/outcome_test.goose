// Stage status and process outcome classification.
namespace outcome_test;

import os;
import std;

import goosetest;
import src.execution.outcome;
import src.platform.process;

fn test_stage_status(outer: goosetest::Test&) {
    assert(outcome::stage_status(process::ProcessResult {
            outcome: process::Outcome.Exited,
            exit_code: 0,
            ..
        }, false) == 0);
    assert(outcome::stage_status(process::ProcessResult {
            outcome: process::Outcome.Exited,
            exit_code: 1,
            ..
        }, false) == 2);
}

fn test_cleanup_requires_reaping(outer: goosetest::Test&) {
    let orphaned = process::ProcessResult {
        outcome: process::Outcome.Exited,
        exit_code: 0,
        pid: 42,
        ..
    };
    assert(!outcome::process_clean(orphaned));
    assert(outcome::process_clean(process::ProcessResult {
            outcome: process::Outcome.Exited,
            exit_code: 0,
            ..
        }));
}
