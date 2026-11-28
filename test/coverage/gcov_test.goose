// Gcov provider tests cover placement, bounded scanning, cleanup, tool choice, and accuracy.
namespace coverage_gcov_test;

import os;
import std;

import goosetest;
import src.coverage.collector;
import src.coverage.gcov;
import src.coverage.gcov_export;
import src.coverage.gcov_parse;
import src.coverage.mapping;
import src.coverage.model;
import src.coverage.provider;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

fn with_collector<F>(project: const u8[:], profile: const u8[:]) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var collector = coverage::new_collector(coverage::CollectorConfig {
            enabled: true,
            project: project,
            profile: profile,
        }, arena, hits, files, targets);
    F(collector);
}

fn gcov_plan(collector: coverage::Collector&, target: const u8[:],
    workspace: const u8[:] = "goosetest_generated") -> coverage::TargetPlan {
    var plan = coverage::TargetPlan {
        target: target,
        ready: true,
        backend: coverage::Backend.Gcov,
    };
    coverage::fill_paths(collector, plan, workspace, "tests");
    plan.compiler.append("/toolchain/bin/gcc-16");
    return plan;
}

fn contains(entries: const u8[:][:], needle: const u8[:]) -> bool {
    for entry in entries {
        if find(entry, needle) >= 0 {
            return true;
        }
    }
    return false;
}

fn check_gcov_prefix(project: const u8[:]) {
    with_collector(project, "debug") {
        collector =>
        var plan = gcov_plan(collector, "default");
        var expected: u8[>..] = [];
        expected.append("GCOV_PREFIX=");
        expected.append(plan.child_root[..]);
        expected.append("/profiles");
        assert(expected[..]
            == "GCOV_PREFIX=goosetest_generated/coverage/default/debug/profiles");
        var entries: const u8[:][>..] = [];
        var storage: u8[>..] = [];
        assert(coverage::test_environment(plan, entries, storage));
        assert(entries.len == 2);
        assert(entries[0] == expected[..]);
        assert(entries[1] == "GCOV_PREFIX_STRIP=64");
        assert(coverage::gcov_strip(plan.object_root[..]) == 64);
        var build_entries: const u8[:][>..] = [];
        var build_storage: u8[>..] = [];
        assert(coverage::build_environment(plan, build_entries, build_storage));
        assert(build_entries.len == 5);
        assert(!contains(build_entries[..], "GCOV_PREFIX"));
    }
}

fn test_gcov_environment(outer: goosetest::Test&) {
    check_gcov_prefix("p");
    check_gcov_prefix("project");
    check_gcov_prefix("/abs/project");
    check_gcov_prefix("");
    with_collector("project", "debug") {
        collector =>
        var llvm = coverage::TargetPlan {
            target: "default",
            ready: true,
            backend: coverage::Backend.Llvm,
        };
        coverage::fill_paths(collector, llvm, "goosetest_generated", "tests");
        var llvm_entries: const u8[:][>..] = [];
        var llvm_storage: u8[>..] = [];
        assert(coverage::test_environment(llvm, llvm_entries, llvm_storage));
        assert(llvm_entries.len == 1);
        assert(!contains(llvm_entries[..], "GCOV_PREFIX"));
        assert(llvm_entries[0]
            == "LLVM_PROFILE_FILE=goosetest_generated/coverage/default/debug/profiles/%p.profraw");
        var unready = coverage::TargetPlan {
            ..
        };
        var empty: const u8[:][>..] = [];
        var empty_storage: u8[>..] = [];
        assert(!coverage::test_environment(unready, empty, empty_storage));
        assert(empty.len == 0);
    }
}

fn test_strip_computation(outer: goosetest::Test&) {
    assert(coverage::gcov_path_depth("/a/b/c") == 3);
    assert(coverage::gcov_path_depth("a/b/c") == 3);
    assert(coverage::gcov_path_depth("/a/b/c/") == 3);
    assert(coverage::gcov_path_depth("/a//b///c") == 3);
    assert(coverage::gcov_path_depth("/") == 0);
    assert(coverage::gcov_path_depth("") == 0);
    assert(coverage::gcov_path_depth("./goosetest_generated") == 2);
    assert(coverage::gcov_strip_margin() == 16);
    assert(coverage::gcov_strip_minimum() == 64);
    assert(coverage::gcov_strip("goosetest_generated") == 64);
    assert(coverage::gcov_strip("./goosetest_generated") == 64);
    assert(coverage::gcov_strip("/project/goosetest_generated") == 64);
    var deep: u8[>..] = [];
    var component: i64 = 0;
    while component < 70 {
        deep.append("/segment");
        component += 1;
    }
    assert(coverage::gcov_path_depth(deep[..]) == 70);
    assert(coverage::gcov_strip(deep[..]) == 86);
    assert(coverage::gcov_strip(deep[..]) > coverage::gcov_path_depth(deep[..]));
}

fn test_profile_scan_budget(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let profiles = str(root, "/profiles");
    assert(make_dir(profiles));
    assert(make_dir(str(profiles, "/sub")));
    assert(make_dir(str(profiles, "/sub/next")));
    assert(write_file(str(profiles, "/b.gcda"), "b"));
    assert(write_file(str(profiles, "/a.gcda"), "a"));
    assert(write_file(str(profiles, "/decoy.gcno"), "no"));
    assert(write_file(str(profiles, "/decoy.profraw"), "no"));
    assert(write_file(str(profiles, "/sub/c.gcda"), "c"));
    assert(write_file(str(profiles, "/sub/next/d.gcda"), "d"));

    var storage: u8[>..] = [];
    var files: const u8[:][>..] = [];
    assert(coverage::gcov_scan(profiles[..], storage, files) == coverage::GcovScanError.None);
    assert(files.len == 4);
    assert(files[0] == str(profiles, "/a.gcda"));
    assert(files[1] == str(profiles, "/b.gcda"));
    assert(files[2] == str(profiles, "/sub/c.gcda"));
    assert(files[3] == str(profiles, "/sub/next/d.gcda"));

    var shallow_storage: u8[>..] = [];
    var shallow: const u8[:][>..] = [];
    assert(coverage::gcov_scan_limited(profiles[..], shallow_storage, shallow,
        coverage::GcovScanLimits {
            max_depth: 1
        }) == coverage::GcovScanError.None);
    assert(shallow.len == 3);
    assert(shallow[2] == str(profiles, "/sub/c.gcda"));

    var limit_storage: u8[>..] = [];
    var limited: const u8[:][>..] = [];
    assert(coverage::gcov_scan_limited(profiles[..], limit_storage, limited,
        coverage::GcovScanLimits {
            max_files: 2
        }) == coverage::GcovScanError.FileLimit);
    assert(limited.len == 0);
    assert(coverage::gcov_scan_limited(profiles[..], limit_storage, limited,
        coverage::GcovScanLimits {
            max_bytes: 8
        }) == coverage::GcovScanError.ByteLimit);
    assert(limited.len == 0);
    assert(coverage::gcov_scan_limited(profiles[..], limit_storage, limited,
        coverage::GcovScanLimits {
            max_dirs: 0
        }) == coverage::GcovScanError.DirectoryLimit);
    assert(limited.len == 0);
    var missing_storage: u8[>..] = [];
    var missing: const u8[:][>..] = [];
    assert(coverage::gcov_scan(str(root, "/absent"), missing_storage, missing)
        == coverage::GcovScanError.MissingDirectory);
    assert(missing.len == 0);
    let only_dirs = str(root, "/only-dirs");
    assert(make_dir(only_dirs));
    assert(make_dir(str(only_dirs, "/d1")));
    assert(make_dir(str(only_dirs, "/d1/d2")));
    assert(make_dir(str(only_dirs, "/d1/d2/d3")));
    var dir_storage: u8[>..] = [];
    var dirs: const u8[:][>..] = [];
    assert(coverage::gcov_scan_limited(only_dirs[..], dir_storage, dirs,
        coverage::GcovScanLimits {
            max_bytes: only_dirs.len + 6
        }) == coverage::GcovScanError.ByteLimit);
    assert(dirs.len == 0);
    assert(coverage::gcov_scan_text(coverage::GcovScanError.FileLimit)
        == "gcov profile count exceeds the limit");
}

fn test_stale_cleanup(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "p");
    filesystem_support::directory(project, "goosetest_generated");
    filesystem_support::directory(project, "goosetest_generated/coverage");
    filesystem_support::directory(project, "goosetest_generated/coverage/default");
    filesystem_support::directory(project, "goosetest_generated/coverage/default/debug");
    filesystem_support::directory(project, "goosetest_generated/coverage/default/debug/profiles");
    let root = "goosetest_generated/coverage/default/debug";
    filesystem_support::write(project, str(root, "/profiles/stale.gcda"), "stale");
    filesystem_support::write(project, str(root, "/profiles/nested.gcda"), "stale");
    filesystem_support::write(project, str(root, "/profiles/keep.txt"), "keep");
    filesystem_support::write(project, str(root, "/profiles/run.profraw"), "stale");
    with_collector(project[..], "debug") {
        collector =>
        var plan = gcov_plan(collector, "default", str(project, "/goosetest_generated"));
        assert(coverage::clean_target(plan));
        assert(!file_exists(str(project, "/", root, "/profiles/stale.gcda")));
        assert(!file_exists(str(project, "/", root, "/profiles/nested.gcda")));
        assert(!file_exists(str(project, "/", root, "/profiles/run.profraw")));
        assert(file_exists(str(project, "/", root, "/profiles/keep.txt")));
        assert(coverage::gcov_clean(str(project, "/", root, "/absent")));
    }
}

fn test_accuracy_label(outer: goosetest::Test&) {
    assert(coverage::select(coverage::Backend.Llvm).accuracy == coverage::Accuracy.Exact);
    assert(coverage::select(coverage::Backend.Llvm, "optimized").accuracy
        == coverage::Accuracy.Exact);
    assert(coverage::select(coverage::Backend.Gcov, "debug").accuracy
        == coverage::Accuracy.Exact);
    assert(coverage::select(coverage::Backend.Gcov, "optimized").accuracy
        == coverage::Accuracy.Approximate);
    assert(coverage::accuracy_for(coverage::Backend.Gcov, "optimized")
        == coverage::Accuracy.Approximate);
    assert(coverage::accuracy_for(coverage::Backend.Gcov, "debug")
        == coverage::Accuracy.Exact);
    assert(coverage::accuracy_for(coverage::Backend.Llvm, "optimized")
        == coverage::Accuracy.Exact);
    assert(coverage::select(coverage::Backend.Gcov, "optimized").capabilities.profiles);
    assert(coverage::select(coverage::Backend.Gcov, "optimized").capabilities.exports_json);
    with_collector("p", "optimized") {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Failed,
            "gcov export failed", "/toolchain/bin/gcc-16", coverage::Backend.Gcov);
        assert(collector.targets[0].accuracy == coverage::Accuracy.Approximate);
    }
    with_collector("p", "debug") {
        collector =>
        coverage::add_failure(collector, "default", coverage::TargetStatus.Failed,
            "gcov export failed", "/toolchain/bin/gcc-16", coverage::Backend.Gcov);
        assert(collector.targets[0].accuracy == coverage::Accuracy.Exact);
    }
}

fn fake_tool(root: const u8[:], name: const u8[:], text: const u8[:]) -> u8[>..] {
    let path = str(root, "/", name);
    assert(write_file(path, str("#!/bin/sh\nprintf '", text, "\\n'\nexit 0\n")));
    assert(filesystem_support::chmod(path, 493) == 0);
    return path;
}

fn test_gcov_tool_resolution(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let limits = process::Limits {
        deadline_ms: 5000,
        grace_ms: 100,
    };
    let sibling = fake_tool(root[..], "gcov-16", "gcov (GNU gcc) 16.2.0");
    let compiler = str(root, "/gcc-16");
    var captured: u8[>..] = [];
    assert(coverage::gcov_sibling(compiler[..], captured));
    assert(captured[..] == sibling[..]);
    var detection = coverage::GcovDetection {
        ..
    };
    assert(coverage::gcov_resolve(compiler[..], ".", root[..], limits, detection));
    assert(detection.status == coverage::GcovStatus.Ready);
    assert(detection.tool[..] == sibling[..]);
    assert(coverage::gcov_resolve(compiler[..], ".", root[..], limits, detection));
    assert(detection.status == coverage::GcovStatus.Ready);

    let llvm_gcov = fake_tool(root[..], "llvm-gcov", "Apple LLVM version 17.0.0");
    var not_gnu = coverage::GcovDetection {
        ..
    };
    assert(!coverage::gcov_matches(llvm_gcov[..], ".", root[..], limits, not_gnu));
    assert(not_gnu.status == coverage::GcovStatus.Unprobed);
    assert(coverage::gcov_matches(sibling[..], ".", root[..], limits, not_gnu));
    assert(not_gnu.status == coverage::GcovStatus.Ready);
    assert(coverage::gcov_failure_text(coverage::GcovStatus.Missing)
        == "gcov is unavailable for the selected C compiler");
    assert(coverage::gcov_failure_text(coverage::GcovStatus.NotGnu) == "gcov is not GNU gcov");
    var no_sibling: u8[>..] = [];
    assert(!coverage::gcov_sibling("/usr/bin/clang", no_sibling));
    assert(!coverage::gcov_sibling("gcc-16", no_sibling));
}

fn test_gcov_resolver_branches(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let limits = process::Limits {
        deadline_ms: 5000,
        grace_ms: 100,
    };
    let compiler = str(root, "/nowhere/gcc-16");
    var absent = coverage::GcovDetection {
        ..
    };
    assert(!coverage::gcov_resolve_in(compiler[..], "", ".", root[..], limits, absent));
    assert(absent.status == coverage::GcovStatus.Missing);
    assert(coverage::gcov_failure_text(absent.status)
        == "gcov is unavailable for the selected C compiler");

    let bin = str(root, "/bin");
    assert(make_dir(bin));
    let on_path = fake_tool(bin[..], "gcov", "gcov (GNU gcc) 16.2.0");
    var found = coverage::GcovDetection {
        ..
    };
    assert(coverage::gcov_resolve_in(compiler[..], bin[..], ".", root[..], limits, found));
    assert(found.status == coverage::GcovStatus.Ready);
    assert(found.tool[..] == on_path[..]);
    assert(coverage::gcov_resolve_in(compiler[..], bin[..], ".", root[..], limits, found));
    assert(found.status == coverage::GcovStatus.Ready);

    let llvm_bin = str(root, "/llvm-bin");
    assert(make_dir(llvm_bin));
    fake_tool(llvm_bin[..], "gcov", "Apple LLVM version 17.0.0");
    var stale_gnu = coverage::GcovDetection {
        ..
    };
    assert(!coverage::gcov_resolve_in(compiler[..], llvm_bin[..], ".", root[..], limits, stale_gnu));
    assert(stale_gnu.status == coverage::GcovStatus.NotGnu);
    assert(coverage::gcov_failure_text(stale_gnu.status) == "gcov is not GNU gcov");

    let sibling_bin = str(root, "/sibling-bin");
    assert(make_dir(sibling_bin));
    let sibling = fake_tool(sibling_bin[..], "gcov-16", "gcov (GNU gcc) 16.2.0");
    var preferred = coverage::GcovDetection {
        ..
    };
    assert(coverage::gcov_resolve_in(str(sibling_bin, "/gcc-16")[..], bin[..], ".", root[..],
        limits, preferred));
    assert(preferred.status == coverage::GcovStatus.Ready);
    assert(preferred.tool[..] == sibling[..]);

    let cancel_bin = str(root, "/cancel-bin");
    assert(make_dir(cancel_bin));
    let cancelling = str(cancel_bin, "/gcov-16");
    assert(write_file(cancelling, "#!/bin/sh\nkill -INT $PPID\nsleep 30\n"));
    assert(filesystem_support::chmod(cancelling, 493) == 0);
    var cancelled = coverage::GcovDetection {
        ..
    };
    assert(!coverage::gcov_resolve_in(str(cancel_bin, "/gcc-16")[..], "", ".", root[..],
        limits, cancelled));
    assert(cancelled.status == coverage::GcovStatus.Cancelled);
    assert(cancelled.cancel_signal == 2);
    assert(coverage::gcov_failure_text(cancelled.status) == "gcov probe was cancelled");
    assert(!coverage::gcov_resolve_in(str(cancel_bin, "/gcc-16")[..], bin[..], ".", root[..],
        limits, cancelled));
    assert(cancelled.status == coverage::GcovStatus.Cancelled);
}

fn parse_fixture(root: const u8[:], text: const u8[:]) -> u8[>..] {
    let path = str(root, "/document.json");
    assert(write_file(path, str(text)));
    return path;
}

fn test_parse_function_records(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let path = parse_fixture(root[..], str(
        "{\"format_version\": \"2\", \"files\": [{\"file\": \"tests.c\", ",
        "\"functions\": [{\"name\": \"called_g6\", \"execution_count\": 6}, ",
        "{\"name\": \"uncalled_g1\", \"execution_count\": 0}]}]}"));
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = coverage::GcovParseBuffers {
        spans: spans,
        names: names,
        symbols: symbols
    };
    let parsed = coverage::parse_gcov(path[..], "tests.c"[..], buffers);
    assert(parsed.error == coverage::GcovParseError.None);
    assert(parsed.symbols.len == 2);
    assert(parsed.symbols[0].name == "called_g6");
    assert(parsed.symbols[0].hits == 6);
    assert(parsed.symbols[1].name == "uncalled_g1");
    assert(parsed.symbols[1].hits == 0);
}

fn test_old_format(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let path = parse_fixture(root[..], str(
        "{\"format_version\": \"1\", \"files\": [{\"file\": \"tests.c\", ",
        "\"functions\": [{\"name\": \"called_g6\", \"execution_count\": 6}]}]}"));
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = coverage::GcovParseBuffers {
        spans: spans,
        names: names,
        symbols: symbols
    };
    let parsed = coverage::parse_gcov(path[..], "tests.c"[..], buffers);
    assert(parsed.error == coverage::GcovParseError.Format);
    assert(parsed.symbols.len == 0);
    assert(coverage::gcov_parse_text(parsed.error) == "gcov JSON format is unsupported");
}

fn test_malformed_json(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    let truncated = parse_fixture(root[..], str(
        "{\"format_version\": \"2\", \"files\": [{\"file\": \"tests.c\", \"functions\": ["));
    var spans: coverage::GcovSymbolSpan[>..] = [];
    var names: u8[>..] = [];
    var symbols: coverage::SymbolCount[>..] = [];
    var buffers = coverage::GcovParseBuffers {
        spans: spans,
        names: names,
        symbols: symbols
    };
    let broken = coverage::parse_gcov(truncated[..], "tests.c"[..], buffers);
    assert(broken.error == coverage::GcovParseError.Malformed);
    assert(broken.symbols.len == 0);
    assert(coverage::gcov_parse_text(broken.error) == "gcov JSON export is malformed");

    let unsupported = parse_fixture(root[..], str(
        "{\"files\": [{\"file\": \"tests.c\", ",
        "\"functions\": [{\"name\": \"called_g6\", \"execution_count\": 6}]}]}"));
    let absent = coverage::parse_gcov(unsupported[..], "tests.c"[..], buffers);
    assert(absent.error == coverage::GcovParseError.Format);
    assert(absent.symbols.len == 0);
}
