// Process entry preserves validation, build, and execution status.

import os;

import src.arguments;
import src.cli;
import src.coverage.wrapper;
import src.fuzz.wrapper;

fn main() {
    if coverage_wrapper::enabled() {
        exit(coverage_wrapper::run());
    }
    if fuzz_wrapper::enabled() {
        exit(fuzz_wrapper::run());
    }
    var project: u8[>..] = [];
    var options = arguments::new_options(project);
    for index in 1..arg_count() {
        var value: u8[>..] = [];
        arg(index, value);
        arguments::consume(options, value);
    }
    arguments::finish(options);
    exit(cli::run(options));
}
