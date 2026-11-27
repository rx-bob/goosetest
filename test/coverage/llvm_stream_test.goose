// Chunked stream reads preserve byte order and unread behavior across chunk boundaries.
namespace coverage_llvm_stream_test;

import os;

import goosetest;
import src.coverage.llvm_stream;
import test_support.selfhost;

fn test_chunk_boundaries(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let path = str(root, "/stream.txt");
    assert(write_file(path, "a b"));
    var chunk: u8[>..] = [];
    var stream = coverage::Stream {
        path: path,
        max_bytes: 3,
        chunk_bytes: 2,
        chunk: copy(chunk),
        ..
    };
    assert(coverage::stream_next(stream) == 'a');
    assert(coverage::stream_next_non_space(stream) == 'b');
    assert(coverage::stream_next(stream) == 'b');
    assert(coverage::stream_next(stream) == -1);
    assert(stream.total == 3);
}

fn test_export_limit(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let path = str(root, "/stream-limit.txt");
    assert(write_file(path, "abcd"));
    var chunk: u8[>..] = [];
    var stream = coverage::Stream {
        path: path,
        max_bytes: 3,
        chunk_bytes: 4,
        chunk: copy(chunk),
        ..
    };
    assert(coverage::stream_next(stream) == -2);
    assert(stream.error == coverage::StreamError.ExportLimit);
}
