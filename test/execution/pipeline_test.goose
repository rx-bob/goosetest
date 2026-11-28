// Build sidecar precedence exposed by the execution pipeline.
namespace pipeline_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.execution.command;
import src.execution.pipeline;
import test_support.selfhost;

fn test_build_input_inherits_main_build(outer: goosetest::Test&) {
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

// A configured target sidecar wins over main.build and is read from the project root.
fn test_build_input_reads_configured_sidecar(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    assert(write_file(str(scratch, "/target.build"), "c_sources = [\"native/a.c\"];\n"));
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    options.project.append(scratch[..]);
    var out: u8[>..] = [];
    let configured = command::Target {
        name: "core",
        build: "target.build",
        workspace: scratch[..],
    };
    assert(pipeline::build_input(options, configured, "main-build;\n", out) == 0);
    assert(out == "c_sources = [\"native/a.c\"];\n");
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
