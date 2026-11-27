// Process results distinguish real exits from launch, signal and resource failures.
namespace process_test;

import os;

import goosetest;
import src.platform.process;
import test_support.process;
import test_support.selfhost;

fn test_exits(outer: goosetest::Test&) {
    let child = selfhost_support::child();
    let cwd = selfhost_support::scratch(outer);
    assert(process_support::begin() == 1);
    for code in["0", "7", "127"] {
        let argv: const u8[:][3] = [child, "exit", code];
        let result = process::run(argv, cwd);
        assert(result.outcome == process::Outcome.Exited);
        assert(result.exit_code == (if code == "0" {
                0
            } else if code == "7" {
                7
            } else {
                127
            }));
        assert(result.reaped);
        assert(result.pid > 0);
        assert(result.native_error == 0);
        assert(result.cleanup_error == 0);
        assert(process_support::reaped(result.pid) == 1);
    }
    assert(process_support::end() == 1);
}

fn test_launch_and_signal(outer: goosetest::Test&) {
    let child = selfhost_support::child();
    let cwd = selfhost_support::scratch(outer);
    assert(process_support::begin() == 1);
    let missing = process::run(["/definitely/missing/goosetest-child"], cwd);
    assert(missing.outcome == process::Outcome.LaunchFailed);
    assert(missing.native_error > 0);
    assert(missing.pid == 0);
    assert(!missing.reaped);
    let argv: const u8[:][3] = [child, "exit", "0"];
    let directory = process::run(argv, "/definitely/missing/goosetest-cwd");
    assert(directory.outcome == process::Outcome.LaunchFailed);
    assert(directory.native_error > 0);
    let signal_argv: const u8[:][2] = [child, "signal"];
    let signaled = process::run(signal_argv, cwd);
    assert(signaled.outcome == process::Outcome.Signaled);
    assert(signaled.signal > 0);
    assert(signaled.exit_code == -1);
    assert(signaled.reaped);
    assert(process_support::reaped(signaled.pid) == 1);
    assert(process_support::end() == 1);
}

fn test_child_only_goose_home(outer: goosetest::Test&) {
    let child = selfhost_support::child();
    let cwd = selfhost_support::scratch(outer);
    assert(process_support::home_save() == 1);
    let argv: const u8[:][3] = [child, "home", "isolated compiler cache"];
    let result = process::run_with_goose_home(argv, cwd, "isolated compiler cache");
    assert(result.outcome == process::Outcome.Exited);
    assert(result.exit_code == 0);
    assert(result.reaped);
    assert(result.cleanup_error == 0);
    assert(process_support::home_unchanged() == 1);
}

fn test_child_environment(outer: goosetest::Test&) {
    let child = selfhost_support::child();
    let cwd = selfhost_support::scratch(outer);
    let output = str(cwd, "/child-env.txt");
    let environment: const u8[:][2] = ["GT_CHILD_VALUE=child value", "GT_EMPTY="];
    let argv: const u8[:][4] = [child, "write-env", output, "GT_CHILD_VALUE"];
    let result = process::run_with_environment(argv, cwd, "", environment);
    assert(result.outcome == process::Outcome.Exited);
    assert(result.exit_code == 0);
    var value: u8[>..] = [];
    assert(read_file(output, value));
    assert(value == "child value");
    let empty_argv: const u8[:][4] = [child, "write-env", output, "GT_EMPTY"];
    let empty_environment: const u8[:][1] = ["GT_EMPTY="];
    let empty = process::run_with_environment(empty_argv, cwd, "", empty_environment);
    assert(empty.outcome == process::Outcome.Exited);
    var empty_value: u8[>..] = [];
    assert(read_file(output, empty_value));
    assert(empty_value.len == 0);
    let home_output = str(cwd, "/child-home.txt");
    let home_argv: const u8[:][4] = [child, "write-env", home_output, "GOOSE_HOME"];
    let home_environment: const u8[:][1] = ["A=1"];
    let home = process::run_with_environment(home_argv, cwd, "/home/value", home_environment);
    assert(home.outcome == process::Outcome.Exited);
    var home_value: u8[>..] = [];
    assert(read_file(home_output, home_value));
    assert(home_value == "/home/value");
    let env_home: const u8[:][1] = ["GOOSE_HOME=/env/home"];
    let direct = process::run_with_environment(home_argv, cwd, "", env_home);
    assert(direct.outcome == process::Outcome.Exited);
    var direct_value: u8[>..] = [];
    assert(read_file(home_output, direct_value));
    assert(direct_value == "/env/home");
}

fn test_output_redirect(outer: goosetest::Test&) {
    let child = selfhost_support::child();
    let cwd = selfhost_support::scratch(outer);
    let output = str(cwd, "/child-stdout.txt");
    let argv: const u8[:][3] = [child, "stdout", "captured output"];
    let result = process::run_to_file(argv, cwd, output);
    assert(result.outcome == process::Outcome.Exited);
    assert(result.exit_code == 0);
    var value: u8[>..] = [];
    assert(read_file(output, value));
    assert(value == "captured output");
}

fn test_invalid(outer: goosetest::Test&) {
    assert(process::run([], ".").outcome == process::Outcome.InvalidInput);
    assert(process::run([""], ".").outcome == process::Outcome.InvalidInput);
    assert(process::run(["x\0y"], ".").outcome == process::Outcome.InvalidInput);
    assert(process::run_with_goose_home(["x"], ".", "bad\0home").outcome == process::Outcome.InvalidInput);
    assert(process::run_with_environment(["x"], ".", "", ["bad"]).outcome
        == process::Outcome.InvalidInput);
    assert(process::run_with_environment(["x"], ".", "", ["=value"]).outcome
        == process::Outcome.InvalidInput);
    assert(process::run_with_environment(["x"], ".", "", ["A=1", "A=2"]).outcome
        == process::Outcome.InvalidInput);
    assert(process::run_to_file(["x"], ".", "bad\0output").outcome == process::Outcome.InvalidInput);
    assert(process::run_to_file(["x"], ".", "/missing/directory/output").outcome
        == process::Outcome.InvalidInput);
    assert(process::run(["x"], "a\0b").outcome == process::Outcome.InvalidInput);
    assert(process::run(["x"], "").outcome == process::Outcome.InvalidInput);
    assert(process::run(["x"], ".", process::Limits {
            deadline_ms: 0,
            ..
        }).outcome
        == process::Outcome.InvalidInput);
    assert(process::run(["x"], ".", process::Limits {
            grace_ms: -1,
            ..
        }).outcome
        == process::Outcome.InvalidInput);
    var long_home: u8[>..] = [];
    for index in 0..4096 {
        long_home.push('x');
    }
    assert(process::run_with_goose_home(["x"], ".", long_home).outcome == process::Outcome.InvalidInput);
}

fn test_bounds(outer: goosetest::Test&) {
    let child = selfhost_support::child();
    let cwd = selfhost_support::scratch(outer);
    var argv: const u8[:][>..] = [];
    argv.push(child);
    argv.push("ok");
    for index in 0..254 {
        argv.push("");
    }
    let exact_count = process::run(argv, cwd);
    assert(exact_count.outcome == process::Outcome.Exited);
    assert(exact_count.exit_code == 0);
    argv.push("");
    assert(process::run(argv, cwd).outcome == process::Outcome.InvalidInput);
    var text: u8[>..] = [];
    for index in 0..65531 - child.len {
        text.push('x');
    }
    let exact_argv: const u8[:][3] = [child, "ok", text];
    let exact_bytes = process::run(exact_argv, cwd);
    assert(exact_bytes.outcome == process::Outcome.Exited);
    assert(exact_bytes.exit_code == 0);
    text.push('x');
    let too_large: const u8[:][3] = [child, "ok", text];
    assert(process::run(too_large, cwd).outcome == process::Outcome.InvalidInput);
    assert(process::run(["x"], ".", process::Limits {
            deadline_ms: 86400001,
            ..
        }).outcome
        == process::Outcome.InvalidInput);
    assert(process::run(["x"], ".", process::Limits {
            grace_ms: 60001,
            ..
        }).outcome
        == process::Outcome.InvalidInput);
}
