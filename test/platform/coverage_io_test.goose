// The writer rejects escaped and oversized paths without leaving a report behind.
namespace coverage_io_test;

import os;

import goosetest;
import src.platform.coverage_io;
import test_support.selfhost;

fn matches(path: u8[:], expected: u8[:]) -> bool {
    var actual: u8[>..] = [];
    if !read_file(path, actual) {
        return false;
    }
    return actual == expected;
}

fn test_path_guards(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    assert(coverage_io::write(root, "../escape.json", "report\n") < 0);
    assert(coverage_io::write(root, "coverage/../../escape.json", "report\n") < 0);
    assert(coverage_io::write(root, "", "report\n") < 0);
    assert(coverage_io::write(root, "/", "report\n") < 0);
    let absolute = str(root, "/absolute/report.json");
    assert(coverage_io::write(root, absolute, "report\n") == 0);
    assert(matches(absolute, "report\n"));

    assert(make_dir(str(root, "/coverage")));
    assert(make_dir(str(root, "/coverage/goose.json")));
    assert(coverage_io::write(root, "coverage/goose.json", "report\n") < 0);
    assert(make_dir(str(root, "/coverage/goose.json")));
}

fn test_output_limit(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    var data: u8[>..] = [];
    for index in 0..8388609 {
        data.push(0);
    }
    assert(data.len == 8388609);
    assert(coverage_io::write(root, "coverage/large.json", data) < 0);
    assert(!file_exists(str(root, "/coverage/large.json")));
}
