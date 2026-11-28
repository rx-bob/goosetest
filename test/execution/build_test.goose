// Compiler profile argv has an exact, independently testable shape.
namespace build_test;

import goosetest;
import src.arguments;
import src.execution.build;

fn test_debug_default_arguments(outer: goosetest::Test&) {
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, "goose", ".goosetest_runner.goose", "/cache/key/default/tests",
        arguments::Profile.Debug, build::Config {
            ..
        });
    assert(argv == ["goose", "build", ".goosetest_runner.goose", "-O0", "--debug", "-o",
        "/cache/key/default/tests"]);
}

fn test_debug_offline_arguments(outer: goosetest::Test&) {
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, "compiler path/goose;$(literal)", "project path/entry.goose",
        "./generated output/tests;$(literal)", arguments::Profile.Debug, build::Config {
            offline: true,
        });
    assert(argv == ["compiler path/goose;$(literal)", "build", "project path/entry.goose", "-O0", "--debug",
        "--offline", "-o", "./generated output/tests;$(literal)"]);
}

fn test_optimized_arguments(outer: goosetest::Test&) {
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, "/opt/goose/bin/goose", "target.goose", "./target/tests",
        arguments::Profile.Optimized, build::Config {
            ..
        });
    assert(argv == ["/opt/goose/bin/goose", "build", "target.goose", "-O2", "-o", "./target/tests"]);
    for value in argv {
        assert(value != "--debug");
        assert(value != "-O0");
    }
}

fn test_coverage_cc_arguments(outer: goosetest::Test&) {
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, "goose", "target.goose", "./target/tests",
        arguments::Profile.Debug, build::Config {
            cc: "/absolute/goosetest",
        });
    assert(argv == ["goose", "build", "target.goose", "-O0", "--debug", "--cc",
        "/absolute/goosetest", "-o", "./target/tests"]);
}

fn test_cache_partition_paths(outer: goosetest::Test&) {
    var debug: u8[>..] = [];
    assert(build::cache_home(debug, "/cache/ws", "default", arguments::Profile.Debug, false));
    assert(debug == "/cache/ws/goose_home/default/debug");
    var optimized: u8[>..] = [];
    assert(build::cache_home(optimized, "/cache/ws", "core", arguments::Profile.Optimized,
        false));
    assert(optimized == "/cache/ws/goose_home/core/optimized");
    var another_target: u8[>..] = [];
    assert(build::cache_home(another_target, "/cache/ws", "database",
        arguments::Profile.Debug, false));
    assert(another_target != debug);
    var missing_workspace: u8[>..] = [];
    assert(!build::cache_home(missing_workspace, "", "default", arguments::Profile.Debug, false));
    var relative_workspace: u8[>..] = [];
    assert(!build::cache_home(relative_workspace, "relative", "default",
        arguments::Profile.Debug, false));
    var too_long: u8[>..] = [];
    var long_workspace: u8[>..] = [];
    long_workspace.push('/');
    for index in 0..4080 {
        long_workspace.push('x');
    }
    assert(!build::cache_home(too_long, long_workspace, "default", arguments::Profile.Debug, false));
}

// Coverage and non-coverage objects never share a compiler home partition.
fn test_cache_partition(outer: goosetest::Test&) {
    var plain: u8[>..] = [];
    assert(build::cache_home(plain, "/cache/ws", "default", arguments::Profile.Debug, false));
    var covered: u8[>..] = [];
    assert(build::cache_home(covered, "/cache/ws", "default", arguments::Profile.Debug, true));
    assert(plain == "/cache/ws/goose_home/default/debug");
    assert(covered == "/cache/ws/goose_home/default/debug-coverage");
    assert(covered != plain);
    var covered_optimized: u8[>..] = [];
    assert(build::cache_home(covered_optimized, "/cache/ws", "core",
        arguments::Profile.Optimized, true));
    assert(covered_optimized == "/cache/ws/goose_home/core/optimized-coverage");
    var plain_optimized: u8[>..] = [];
    assert(build::cache_home(plain_optimized, "/cache/ws", "core",
        arguments::Profile.Optimized, false));
    assert(plain_optimized == "/cache/ws/goose_home/core/optimized");
    assert(covered_optimized != plain_optimized);
    // Exact boundary: workspace + "/goose_home/default/debug" is at most 4095 bytes.
    var exact_workspace: u8[>..] = [];
    exact_workspace.push('/');
    for index in 0..4069 {
        exact_workspace.push('x');
    }
    var exact: u8[>..] = [];
    assert(build::cache_home(exact, exact_workspace, "default", arguments::Profile.Debug, false));
    assert(exact.len == 4095);
    exact_workspace.push('x');
    var over: u8[>..] = [];
    assert(!build::cache_home(over, exact_workspace, "default", arguments::Profile.Debug, false));
    var covered_exact_workspace: u8[>..] = [];
    covered_exact_workspace.push('/');
    for index in 0..4060 {
        covered_exact_workspace.push('x');
    }
    var covered_exact: u8[>..] = [];
    assert(build::cache_home(covered_exact, covered_exact_workspace, "default",
        arguments::Profile.Debug, true));
    assert(covered_exact.len == 4095);
    covered_exact_workspace.push('x');
    var covered_over: u8[>..] = [];
    assert(!build::cache_home(covered_over, covered_exact_workspace, "default",
        arguments::Profile.Debug, true));
}
