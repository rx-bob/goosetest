// Lexical validation rejects traversal while accepting import-safe relative roots.
namespace config_validation_test;

import goosetest;
import src.config.validation;

fn test_target_names_and_paths(outer: goosetest::Test&) {
    assert(config::valid_target_name("core_2"));
    assert(!config::valid_target_name("Core"));
    assert(!config::valid_target_name("cache"));
    assert(config::valid_path("goosetest_core.goose", true, false));
    assert(config::valid_path("tests/request"));
    assert(config::valid_path("tests/request", false, true));
    assert(!config::valid_path("tests/../request"));
    assert(!config::valid_path("/tests/request"));
    assert(!config::valid_path("tests\\request"));
    assert(!config::valid_path("goosetest_core.build", true, false));
}

fn test_build_paths(outer: goosetest::Test&) {
    assert(config::valid_build_path("goosetest_root.build"));
    assert(config::valid_build_path("native/staging.build"));
    assert(!config::valid_build_path(".build"));
    assert(!config::valid_build_path("root.goose"));
    assert(!config::valid_build_path("/root.build"));
    assert(!config::valid_build_path("../root.build"));
    assert(!config::valid_build_path("native/../root.build"));
    assert(!config::valid_build_path("native/./root.build"));
    assert(!config::valid_build_path("native//root.build"));
    assert(!config::valid_build_path("native\\root.build"));
    var maximum: u8[>..] = [];
    for _ in 0..4090 {
        maximum.push('a');
    }
    maximum.append(".build");
    assert(maximum.len == 4096);
    assert(config::valid_build_path(maximum));
    var overlong: u8[>..] = [];
    for _ in 0..4091 {
        overlong.push('a');
    }
    overlong.append(".build");
    assert(overlong.len == 4097);
    assert(!config::valid_build_path(overlong));
}

fn test_hook_paths(outer: goosetest::Test&) {
    assert(config::valid_hook("test_support.selfhost::prepare"));
    assert(config::valid_hook("mod::run"));
    assert(config::valid_hook("a.b.c::d"));
    assert(!config::valid_hook("prepare"));
    assert(!config::valid_hook("::prepare"));
    assert(!config::valid_hook("mod::"));
    assert(!config::valid_hook("a::b::c"));
    assert(!config::valid_hook("a b::c"));
    assert(!config::valid_hook("a::b c"));
    assert(!config::valid_hook("a/../b::c"));
    assert(!config::valid_hook("a..b::c"));
    assert(!config::valid_hook("a::1bad"));
    assert(!config::valid_hook("a:b"));
}

fn test_package_names(outer: goosetest::Test&) {
    assert(config::valid_package_name("goosetest"));
    assert(config::valid_package_name("test_support"));
    assert(!config::valid_package_name(""));
    assert(!config::valid_package_name("bad-name"));
    assert(!config::valid_package_name("a/b"));
    assert(!config::valid_package_name("import"));
}
