// Incomplete generation cannot claim files; publication writes the one runner source.
namespace artifacts_test;

import os;
import std;

import goosetest;
import src.generation.artifacts;
import src.generation.model;
import src.platform.filesystem;
import src.platform.staging;
import test_support.generation;
import test_support.selfhost;

fn test_incomplete_output_rejected(outer: goosetest::Test&) {
    generation_support::with_output() {
        output =>
        generation::append_source(output, "// goosetest:ephemeral-v1\nnamespace generated;\n");
        assert(artifacts::publish(-1, output) == -1);
    }
}

fn test_publication_replaces_owned_modules(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    assert(write_file(str(root, "/goosetest_root.goose"), "// owned root\n"));
    let fd = staging::create(root);
    assert(fd >= 0);
    assert(staging::prepare(fd, "case_0.goose\nrunner.goose\n") == 0);
    assert(staging::write(fd, "case_0.goose", "namespace retired;\n") == 0);
    assert(staging::write(fd, "runner.goose", "namespace retired;\n") == 0);
    assert(staging::finish(fd, "case_0.goose\nrunner.goose\n") == 0);
    generation_support::with_output() {
        output =>
        generation::append_source(output, "// goosetest:ephemeral-v1\nnamespace replacement;\n");
        output.complete = true;
        assert(artifacts::publish(fd, output) == 0);
    }
    assert(filesystem::missing(filesystem::kind(fd, "case_0.goose")) != 0);
    var text: u8[>..] = [];
    assert(filesystem::read(fd, "runner.goose", text, 100) == 0);
    assert(text == "// goosetest:ephemeral-v1\nnamespace replacement;\n");
    generation_support::with_output() {
        output =>
        generation::append_source(output, "// goosetest:ephemeral-v1\nnamespace target;\n");
        output.complete = true;
        assert(artifacts::publish(fd, output, "core") == 0);
    }
    text.clear();
    let core = filesystem::open_directory(fd, "core");
    assert(core >= 0);
    assert(filesystem::read(filesystem::directory_fd(core), "runner.goose", text, 100) == 0);
    assert(text == "// goosetest:ephemeral-v1\nnamespace target;\n");
    assert(filesystem::close_directory(core) == 0);
    text.clear();
    assert(filesystem::read(fd, "runner.goose", text, 100) == 0);
    assert(text == "// goosetest:ephemeral-v1\nnamespace replacement;\n");
    assert(filesystem::close_project(fd) == 0);
}
