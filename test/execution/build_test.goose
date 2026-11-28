// Compiler profile argv has an exact, independently testable shape.
namespace build_test;

import goosetest;
import src.arguments;
import src.execution.build;

fn test_debug_default_arguments(outer: goosetest::Test&) {
    var argv: const u8[:][>..] = [];
    build::append_arguments(argv, "goose", "goosetest_root.goose", "./goosetest_generated/tests",
        arguments::Profile.Debug, build::Config {
            ..
        });
    assert(argv == ["goose", "build", "goosetest_root.goose", "-O0", "--debug", "-o",
        "./goosetest_generated/tests"]);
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
    var legacy_debug: u8[>..] = [];
    assert(build::cache_home(legacy_debug, "", "default", arguments::Profile.Debug, false));
    assert(legacy_debug == "./goosetest_generated/cache/default/debug");
    var legacy_optimized: u8[>..] = [];
    assert(build::cache_home(legacy_optimized, "/tmp/compiler cache", "default",
        arguments::Profile.Optimized, false));
    assert(legacy_optimized == "/tmp/compiler cache/default/optimized");
    var configured: u8[>..] = [];
    assert(build::cache_home(configured, "relative cache", "core", arguments::Profile.Debug, false));
    assert(configured == "./relative cache/core/debug");
    var another_target: u8[>..] = [];
    assert(build::cache_home(another_target, "relative cache", "database",
        arguments::Profile.Debug, false));
    assert(another_target != configured);
    var long_root: u8[>..] = [];
    for index in 0..4090 {
        long_root.push('x');
    }
    var too_long: u8[>..] = [];
    assert(!build::cache_home(too_long, long_root, "default", arguments::Profile.Debug, false));
}

// Coverage and non-coverage objects never share a partition, and a disabled build keeps the
// historical path so existing projects and fixtures stay valid.
fn test_cache_partition(outer: goosetest::Test&) {
    var plain: u8[>..] = [];
    assert(build::cache_home(plain, "", "default", arguments::Profile.Debug, false));
    assert(plain == "./goosetest_generated/cache/default/debug");
    var covered: u8[>..] = [];
    assert(build::cache_home(covered, "", "default", arguments::Profile.Debug, true));
    assert(covered == "./goosetest_generated/cache/default/debug-coverage");
    assert(covered != plain);
    var covered_optimized: u8[>..] = [];
    assert(build::cache_home(covered_optimized, "/tmp/cache", "core",
        arguments::Profile.Optimized, true));
    assert(covered_optimized == "/tmp/cache/core/optimized-coverage");
    var plain_optimized: u8[>..] = [];
    assert(build::cache_home(plain_optimized, "/tmp/cache", "core",
        arguments::Profile.Optimized, false));
    assert(plain_optimized == "/tmp/cache/core/optimized");
    assert(covered_optimized != plain_optimized);
    var long_root: u8[>..] = [];
    for index in 0..4080 {
        long_root.push('x');
    }
    var too_long: u8[>..] = [];
    assert(!build::cache_home(too_long, long_root, "default", arguments::Profile.Debug, true));
    // Exact boundary: the accepted path is at most 4095 bytes. For target "default" and the
    // debug profile the plain suffix is 14 bytes and the coverage suffix is 23, so the
    // largest absolute root is 4081 (plain) or 4072 (covered) and one byte more is rejected.
    var plain_exact_root: u8[>..] = [];
    plain_exact_root.push('/');
    for index in 0..4080 {
        plain_exact_root.push('x');
    }
    var plain_exact: u8[>..] = [];
    assert(build::cache_home(plain_exact, plain_exact_root, "default", arguments::Profile.Debug,
        false));
    assert(plain_exact.len == 4095);
    plain_exact_root.push('x');
    var plain_over: u8[>..] = [];
    assert(!build::cache_home(plain_over, plain_exact_root, "default", arguments::Profile.Debug,
        false));
    var covered_exact_root: u8[>..] = [];
    covered_exact_root.push('/');
    for index in 0..4071 {
        covered_exact_root.push('x');
    }
    var covered_exact: u8[>..] = [];
    assert(build::cache_home(covered_exact, covered_exact_root, "default",
        arguments::Profile.Debug, true));
    assert(covered_exact.len == 4095);
    covered_exact_root.push('x');
    var covered_over: u8[>..] = [];
    assert(!build::cache_home(covered_over, covered_exact_root, "default",
        arguments::Profile.Debug, true));
}
