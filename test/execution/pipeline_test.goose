// Build sidecar precedence exposed by the execution pipeline.
namespace pipeline_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.execution.command;
import src.execution.pipeline;
import test_support.selfhost;

fn test_build_input_prefers_target_sidecar(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    options.project.append(scratch[..]);
    var out: u8[>..] = [];
    let inherited = command::Target {
        name: "core",
        build: "",
        workspace: scratch[..],
    };
    assert(pipeline::build_input(options, inherited, "main-build;\n", out) == 0);
    assert(out == "main-build;\n");
}

fn test_build_input_without_sidecar(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    options.project.append(scratch[..]);
    var out: u8[>..] = [];
    let configured = command::Target {
        name: "core",
        build: "",
        workspace: scratch[..],
    };
    assert(pipeline::build_input(options, configured, "", out) == 0);
    assert(out.len == 0);
}
