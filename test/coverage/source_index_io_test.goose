// Source index IO reads only listed compiled files and leaves excluded files untouched.
namespace coverage_source_index_io_test;

import std;

import goosetest;
import src.coverage.model;
import src.coverage.source_index;
import src.coverage.source_index_io;
import test_support.filesystem;
import test_support.selfhost;

fn test_build_reads_listed_files(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    let first = "namespace alpha;\nfn one() {}\n";
    let second = "namespace beta;\nfn two() {}\n";
    filesystem_support::write(project, "src/a.goose", first);
    filesystem_support::write(project, "src/b.goose", second);
    filesystem_support::write(project, "src/ignored.goose", "namespace gamma;\nfn ignored() {}\n");
    var functions: coverage::SourceFunction[>..] = [];
    var names: u8[>..] = [];
    var warnings: coverage::Warning[>..] = [];
    var buffers = coverage::SourceIndexBuffers {
        functions: functions,
        names: names,
        warnings: warnings,
    };
    let files: const u8[:][2] = ["src/a.goose", "src/b.goose"];
    assert(coverage::build_index(project, files, buffers) == coverage::SourceIndexError.None);
    assert(buffers.functions.len == 2);
    assert(coverage::source_name(buffers, buffers.functions[0]) == "alpha::one");
    assert(coverage::source_name(buffers, buffers.functions[1]) == "beta::two");
    assert(buffers.scanned_bytes == first.len + second.len);
    assert(buffers.warnings.len == 0);
}
