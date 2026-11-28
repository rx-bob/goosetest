// Collector keeps target keys, failure flags, paths, artifacts, and environments bounded.
namespace coverage_collector_test;

import os;
import std;

import goosetest;
import src.arguments;
import src.config.validation;
import src.coverage.collector;
import src.coverage.llvm;
import src.discovery.paths;
import test_support.filesystem;
import test_support.selfhost;

fn with_collector<F>(project: const u8[:], profile: const u8[:], enabled: bool = true) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: enabled,
            project: project,
            profile: profile,
        }, arena, hits, files, targets);
    F(collector);
}

fn prepared_plan(collector: coverage::Collector&, target: const u8[:]) -> coverage::TargetPlan {
    var plan = coverage::TargetPlan {
        target: target,
        ready: true,
        backend: coverage::Backend.Llvm,
    };
    coverage::fill_paths(collector, plan, "tests");
    plan.compiler.append("/usr/bin/clang");
    return plan;
}

fn test_target_key(outer: goosetest::Test&) {
    assert(coverage::target_key("") == "default");
    assert(coverage::target_key("default") == "default");
    assert(coverage::target_key("linux") == "linux");
    assert(coverage::valid_target_key("", false));
    assert(coverage::valid_target_key("linux", true));
    assert(!coverage::valid_target_key("", true));
}

// Config decoding and the coverage layer share one 48-byte bound: a name config accepts is
// always a legal single path segment, and one byte more is rejected by both.
fn test_target_key_shared_bound(outer: goosetest::Test&) {
    assert(discovery::MAX_TARGET_NAME_BYTES == 48);
    var name: u8[>..] = [];
    for index in 0..discovery::MAX_TARGET_NAME_BYTES {
        name.push('x');
    }
    assert(config::valid_target_name(name[..]));
    assert(coverage::valid_target_key(name[..], true));
    assert(coverage::valid_target_key(name[..], false));
    name.push('x');
    assert(!config::valid_target_name(name[..]));
    assert(!coverage::valid_target_key(name[..], true));
    assert(!coverage::valid_target_key(name[..], false));
}

fn test_prepare_rejects_invalid_key(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            configured: true,
            project: project[..],
        }, arena, hits, files, targets);
    var project_text: u8[>..] = [];
    var options = arguments::new_options(project_text);
    let plan = coverage::prepare(collector, options, "../escape", "goosetest_root.goose", "tests");
    assert(!plan.ready);
    assert(plan.error == "target key is not a single directory name");
    assert(plan.child_root[..] == "");
    // Validation precedes directory creation, so nothing escaped the project.
    assert(!is_dir(str(project, "/goosetest_generated")));
    assert(!is_dir(str(scratch, "/escape")));
}

fn test_failure_marks_collector(outer: goosetest::Test&) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
        }, arena, hits, files, targets);
    coverage::add_failure(collector, "default", coverage::TargetStatus.Incomplete,
        "provider failed", "/usr/bin/clang", coverage::Backend.Llvm);
    assert(collector.failure);
    assert(collector.targets.len == 1);
    assert(coverage::span_text(collector, collector.targets[0].target) == "default");
    assert(coverage::span_text(collector, collector.targets[0].error) == "provider failed");
    assert(coverage::span_text(collector, collector.targets[0].compiler) == "/usr/bin/clang");
    assert(collector.targets[0].backend == coverage::Backend.Llvm);
    assert(collector.targets[0].status == coverage::TargetStatus.Incomplete);
}

fn test_plan_failure_keeps_honest_toolchain(outer: goosetest::Test&) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
        }, arena, hits, files, targets);
    var undetected = coverage::TargetPlan {
        target: "default",
    };
    coverage::add_plan_failure(collector, undetected, "default", coverage::TargetStatus.Failed,
        "cannot determine the C compiler");
    assert(coverage::span_text(collector, collector.targets[0].compiler) == "");
    assert(collector.targets[0].backend == coverage::Backend.Unknown);
    var detected = coverage::TargetPlan {
        target: "default",
        ready: true,
        backend: coverage::Backend.Llvm,
    };
    detected.compiler.append("/usr/bin/clang");
    coverage::add_plan_failure(collector, detected, "default", coverage::TargetStatus.Failed,
        "compilation failed");
    assert(coverage::span_text(collector, collector.targets[1].compiler) == "/usr/bin/clang");
    assert(collector.targets[1].backend == coverage::Backend.Llvm);
    assert(collector.targets.len == 2);
}

fn test_selection_warning_once(outer: goosetest::Test&) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
        }, arena, hits, files, targets);
    var failed_build = coverage::TargetPlan {
        ready: true,
        backend: coverage::Backend.Llvm,
    };
    failed_build.compiler.append("/usr/bin/clang");
    coverage::fail_plan(collector, failed_build, "first", coverage::TargetStatus.Failed,
        "compilation failed");
    assert(!collector.selection_warned);
    assert(collector.targets.len == 1);
    let unsupported = coverage::TargetPlan {
        selection: true,
        backend: coverage::Backend.Unknown,
        error: "unsupported C compiler",
    };
    coverage::fail_plan(collector, unsupported, "second", coverage::TargetStatus.Failed,
        "unsupported C compiler");
    assert(collector.selection_warned);
    assert(collector.targets.len == 2);
    coverage::fail_plan(collector, unsupported, "third", coverage::TargetStatus.Failed,
        "unsupported C compiler");
    assert(collector.selection_warned);
    assert(collector.targets.len == 3);
    assert(coverage::span_text(collector, collector.targets[2].target) == "third");
    assert(coverage::span_text(collector, collector.targets[2].error)
        == "unsupported C compiler");
    assert(collector.targets[2].backend == coverage::Backend.Unknown);
}

fn test_warning_line(outer: goosetest::Test&) {
    let merge_warning = coverage::Warning {
        code: "ambiguous_function",
        target: "",
        message: "main",
    };
    assert(coverage::warning_line(merge_warning)
        == "WARNING: coverage ambiguous_function: main\n");
    let target_warning = coverage::Warning {
        code: "ambiguous_function",
        target: "linux",
        message: "main",
    };
    assert(coverage::warning_line(target_warning)
        == "WARNING: coverage ambiguous_function linux: main\n");
}

fn test_fill_paths(outer: goosetest::Test&) {
    with_collector("p", "debug") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "linux",
        };
        coverage::fill_paths(collector, plan, "linux/tests");
        assert(plan.child_root[..] == "goosetest_generated/coverage/linux/debug");
        assert(plan.tool_root[..] == "p/goosetest_generated/coverage/linux/debug");
        assert(plan.tool_binary[..] == "p/goosetest_generated/linux/tests");
    }
    with_collector(".", "release") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "",
        };
        coverage::fill_paths(collector, plan, "tests");
        assert(plan.child_root[..] == "goosetest_generated/coverage/default/release");
        assert(plan.tool_root[..] == "goosetest_generated/coverage/default/release");
        assert(plan.tool_binary[..] == "goosetest_generated/tests");
    }
    with_collector("", "debug") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "linux",
        };
        coverage::fill_paths(collector, plan, "linux/tests");
        assert(plan.tool_root[..] == "goosetest_generated/coverage/linux/debug");
        assert(plan.tool_binary[..] == "goosetest_generated/linux/tests");
    }
    with_collector("p/", "debug") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "linux",
        };
        coverage::fill_paths(collector, plan, "linux/tests");
        assert(plan.tool_root[..] == "p/goosetest_generated/coverage/linux/debug");
        assert(plan.tool_binary[..] == "p/goosetest_generated/linux/tests");
    }
    with_collector("/abs/p", "debug") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "linux",
        };
        coverage::fill_paths(collector, plan, "linux/tests");
        assert(plan.tool_root[..] == "/abs/p/goosetest_generated/coverage/linux/debug");
        assert(plan.tool_binary[..] == "/abs/p/goosetest_generated/linux/tests");
    }
}

fn test_make_coverage_dirs(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    with_collector(project[..], "debug") {
        collector =>
        var plan = prepared_plan(collector, "linux");
        assert(coverage::make_coverage_dirs(collector, plan));
        var target_listing: u8[>..] = [];
        var profile_listing: u8[>..] = [];
        assert(list_dir(str(project, "/goosetest_generated/coverage/linux/debug"),
            target_listing));
        assert(list_dir(str(project, "/goosetest_generated/coverage/linux/debug/profiles"),
            profile_listing));
    }
}

fn test_clean_target(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    filesystem_support::directory(project, "goosetest_generated");
    filesystem_support::directory(project, "goosetest_generated/coverage");
    filesystem_support::directory(project, "goosetest_generated/coverage/default");
    filesystem_support::directory(project, "goosetest_generated/coverage/default/debug");
    filesystem_support::directory(project, "goosetest_generated/coverage/default/debug/profiles");
    filesystem_support::directory(project, "goosetest_generated/coverage/other");
    filesystem_support::directory(project, "goosetest_generated/coverage/other/debug");
    let root = "goosetest_generated/coverage/default/debug";
    filesystem_support::write(project, str(root, "/profiles/1.profraw"), "stale");
    filesystem_support::write(project, str(root, "/profiles/merged.profdata"), "stale");
    filesystem_support::write(project, str(root, "/profiles/keep.txt"), "keep");
    filesystem_support::write(project, str(root, "/export.json"), "stale");
    filesystem_support::write(project, str(root, "/merged.profdata"), "stale");
    filesystem_support::write(project, str(root, "/exit.c"), "stale");
    filesystem_support::write(project, str(root, "/compiled-c.txt"), "stale");
    filesystem_support::write(project, str(root, "/compile.log"), "legacy stale");
    filesystem_support::write(project, str(root, "/toolchain.txt"), "stale");
    filesystem_support::write(project, str(root, "/compiler-version.txt"), "stale");
    filesystem_support::write(project, str(root, "/unrelated.txt"), "keep");
    filesystem_support::directory(project, str(root, "/gcov-pairs"));
    filesystem_support::write(project, str(root, "/gcov-pairs/0.gcda"), "stale");
    filesystem_support::write(project, str(root, "/gcov-pairs/0.gcno"), "stale");
    filesystem_support::write(project, str(root, "/gcov-pairs/1.json"), "stale");
    filesystem_support::write(project, "goosetest_generated/coverage/other/debug/compiled-c.txt",
        "other target");
    filesystem_support::directory(project, "coverage");
    filesystem_support::write(project, "coverage/goose.json", "report");
    with_collector(project[..], "debug") {
        collector =>
        var plan = prepared_plan(collector, "default");
        assert(coverage::clean_target(plan));
        assert(!file_exists(str(project, "/", root, "/profiles/1.profraw")));
        assert(!file_exists(str(project, "/", root, "/profiles/merged.profdata")));
        assert(!file_exists(str(project, "/", root, "/export.json")));
        assert(!file_exists(str(project, "/", root, "/merged.profdata")));
        assert(!file_exists(str(project, "/", root, "/exit.c")));
        assert(!file_exists(str(project, "/", root, "/compiled-c.txt")));
        assert(!file_exists(str(project, "/", root, "/compile.log")));
        assert(!file_exists(str(project, "/", root, "/toolchain.txt")));
        assert(!file_exists(str(project, "/", root, "/compiler-version.txt")));
        assert(!file_exists(str(project, "/", root, "/gcov-pairs/0.gcda")));
        assert(!file_exists(str(project, "/", root, "/gcov-pairs/0.gcno")));
        assert(!file_exists(str(project, "/", root, "/gcov-pairs/1.json")));
        assert(file_exists(str(project, "/", root, "/profiles/keep.txt")));
        assert(file_exists(str(project, "/", root, "/unrelated.txt")));
        // Adversarial stale data: a nested profile is never read (the merge lists only flat
        // *.profraw), so it may stay on disk without contributing, while every flat profile
        // the merge would read was removed above.
        filesystem_support::directory(project, str(root, "/profiles/deep"));
        filesystem_support::directory(project, str(root, "/profiles/deep/gcda"));
        filesystem_support::write(project, str(root, "/profiles/deep/old.profraw"), "deep");
        filesystem_support::write(project, str(root, "/profiles/deep/old.profdata"), "deep");
        filesystem_support::write(project, str(root, "/profiles/deep/gcda/old.gcda"), "deep");
        filesystem_support::write(project, str(root, "/profiles/deep/gcda/old.profraw"), "deep");
        var storage: u8[>..] = [];
        var collected: const u8[:][>..] = [];
        assert(coverage::collect_profiles(str(project, "/", root, "/profiles"), storage, collected) == 0);
        assert(collected.len == 0);
        assert(storage.len == 0);
        assert(file_exists(str(project, "/", root, "/profiles/deep/old.profraw")));
        // Other targets and the report directory are never part of this target's cleanup.
        var other: u8[>..] = [];
        assert(read_file(str(project, "/goosetest_generated/coverage/other/debug/compiled-c.txt"),
            other));
        assert(other == "other target");
        var report: u8[>..] = [];
        assert(read_file(str(project, "/coverage/goose.json"), report));
        assert(report == "report");
    }
}

fn test_build_environment(outer: goosetest::Test&) {
    with_collector("p", "debug") {
        collector =>
        var plan = prepared_plan(collector, "default");
        var entries: const u8[:][>..] = [];
        var storage: u8[>..] = [];
        assert(coverage::build_environment(plan, entries, storage));
        assert(entries.len == 5);
        assert(entries[0] == "GOOSETEST_COVERAGE_CC=1");
        assert(entries[1] == "GOOSETEST_COVERAGE_PROVIDER=llvm");
        assert(entries[2] == "GOOSETEST_COVERAGE_REAL_CC=/usr/bin/clang");
        assert(entries[3] == "GOOSETEST_COVERAGE_SHIM=goosetest_generated/coverage/default/debug/exit.c");
        assert(entries[4] == "GOOSETEST_COVERAGE_LOG=goosetest_generated/coverage/default/debug/compiled-c.txt");
    }
}

fn test_test_environment(outer: goosetest::Test&) {
    with_collector("p", "debug") {
        collector =>
        var plan = prepared_plan(collector, "default");
        var entries: const u8[:][>..] = [];
        var storage: u8[>..] = [];
        assert(coverage::test_environment(plan, entries, storage));
        assert(entries.len == 1);
        assert(entries[0]
            == "LLVM_PROFILE_FILE=goosetest_generated/coverage/default/debug/profiles/%p.profraw");
    }
}

fn test_gcov_test_environment(outer: goosetest::Test&) {
    with_collector("p", "debug") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "default",
            ready: true,
            backend: coverage::Backend.Gcov,
        };
        coverage::fill_paths(collector, plan, "tests");
        plan.compiler.append("/toolchain/bin/gcc-16");
        var entries: const u8[:][>..] = [];
        var storage: u8[>..] = [];
        assert(coverage::build_environment(plan, entries, storage));
        assert(entries.len == 5);
        assert(entries[1] == "GOOSETEST_COVERAGE_PROVIDER=gcov");
        assert(entries[2] == "GOOSETEST_COVERAGE_REAL_CC=/toolchain/bin/gcc-16");
        var test_entries: const u8[:][>..] = [];
        var test_storage: u8[>..] = [];
        assert(coverage::test_environment(plan, test_entries, test_storage));
        assert(test_entries.len == 2);
        assert(test_entries[0]
            == "GCOV_PREFIX=goosetest_generated/coverage/default/debug/profiles");
        assert(test_entries[1] == "GCOV_PREFIX_STRIP=64");
    }
}

fn test_environment_requires_prepared_plan(outer: goosetest::Test&) {
    with_collector("p", "debug") {
        collector =>
        var plan = coverage::TargetPlan {
            target: "default",
        };
        coverage::fill_paths(collector, plan, "tests");
        plan.compiler.append("/usr/bin/clang");
        var entries: const u8[:][>..] = [];
        var storage: u8[>..] = [];
        assert(!coverage::build_environment(plan, entries, storage));
        assert(!coverage::test_environment(plan, entries, storage));
        assert(entries.len == 0);
    }
}
