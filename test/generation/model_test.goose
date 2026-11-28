// Generation errors retain their first cause and the single buffer keeps its byte bound.
namespace generation_model_test;

import std;

import goosetest;
import src.generation.model;
import test_support.generation;

fn test_invalid_limits(outer: goosetest::Test&) {
    generation_support::with_output(generation::Limits {
            max_source_bytes: -1
        }) {
        output =>
        assert(generation::status(output) == 2);
        assert(output.error.len > 0);
        generation::fail(output, "later", "must not replace the first error");
        assert(output.error == "generation limits must be nonnegative");
    }
}

fn test_single_buffer_bound(outer: goosetest::Test&) {
    generation_support::with_output(generation::Limits {
            max_source_bytes: 4
        }) {
        output =>
        generation::append_source(output, "abcd");
        assert(output.error.len == 0);
        assert(output.source == "abcd");
        generation::append_source(output, "e");
        assert(find(output.error[..], "max_source_bytes exceeded") >= 0);
        assert(output.source == "abcd");
        generation::append_source(output, "ignored");
        assert(output.source == "abcd");
        assert(generation::status(output) == 2);
    }
}
