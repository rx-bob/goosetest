// Prepared ownership constrains writes and completion accepts only an exact status record.
namespace staging_test;

import os;
import std;

import goosetest;
import src.platform.filesystem;
import src.platform.staging;
import test_support.filesystem;
import test_support.selfhost;

fn test_claimed_names(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    assert(write_file(str(root, "/goosetest_root.goose"), "// owned root\n"));
    let fd = staging::create(root);
    assert(fd >= 0);
    assert(staging::prepare(fd, "runner.goose\n") == 0);
    assert(staging::write(fd, "unclaimed.goose", "unowned") != 0);
    assert(staging::write(fd, "../escape.goose", "escape") != 0);
    assert(staging::write(fd, "runner.goose", "namespace generated;\n") == 0);
    assert(staging::finish(fd, "runner.goose\n") == 0);
    assert(filesystem::close_project(fd) == 0);
    assert(!file_exists(str(root, "/escape.goose")));
}

fn test_lock_contention(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    assert(write_file(str(root, "/goosetest_root.goose"), "// owned root\n"));
    let held = staging::create(root);
    assert(held >= 0);
    let blocked = staging::create(root);
    assert(blocked < 0);
    assert(staging::contended(blocked));
    assert(filesystem::close_project(held) == 0);
    let retry = staging::create(root);
    assert(retry >= 0);
    assert(!staging::contended(retry));
    assert(!staging::contended(0));
    assert(!staging::contended(-2));
    assert(filesystem::close_project(retry) == 0);
}

fn test_completion_bytes(outer: goosetest::Test&) {
    let root = selfhost_support::scratch(outer);
    assert(write_file(str(root, "/goosetest_root.goose"), "// owned root\n"));
    let fd = staging::create(root);
    assert(fd >= 0);
    assert(staging::completion(fd, 0) != 0);
    let completion = str(root, "/goosetest_generated/completion");
    assert(write_file(completion, "0\n"));
    assert(staging::completion(fd, 0) == 0);
    assert(staging::completion(fd, 1) != 0);
    assert(write_file(completion, "0\nextra"));
    assert(staging::completion(fd, 0) != 0);
    assert(filesystem::close_project(fd) == 0);
}

// The workspace path is derived from realpath(project), so alternate spellings collide and
// an unrelated project gets its own lock. Base creation writes nothing inside the project.
fn test_workspace_resolution(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "project");
    let base = str(scratch, "/cache");
    assert(make_dir(base));
    var first: u8[>..] = [];
    let fd = staging::workspace(project, base, first);
    assert(fd >= 0);
    assert(first.len > base.len + 1);
    assert(first[..base.len] == base);
    assert(first[base.len] == '/');
    // The lock and cache live under the base; the project keeps only its authored tree.
    assert(!file_exists(str(project, "/lock")));
    assert(!file_exists(str(project, "/.goosetest_runner.goose")));
    assert(!is_dir(str(project, "/goose_home")));
    assert(is_dir(first));
    assert(staging::prepare_dirs(first[..], "default", "debug", false) == 0);
    assert(is_dir(str(first, "/default")));
    assert(is_dir(str(first, "/goose_home/default/debug")));
    assert(staging::prepare_dirs(first[..], "default", "debug", true) == 0);
    assert(is_dir(str(first, "/goose_home/default/debug-coverage")));
    assert(filesystem::close_project(fd) == 0);

    var slash: u8[>..] = [];
    let slash_fd = staging::workspace(str(project, "/"), base, slash);
    assert(slash_fd >= 0);
    assert(slash == first);
    assert(filesystem::close_project(slash_fd) == 0);

    var dotted: u8[>..] = [];
    let dotted_fd = staging::workspace(str(project, "/."), base, dotted);
    assert(dotted_fd >= 0);
    assert(dotted == first);
    assert(filesystem::close_project(dotted_fd) == 0);

    // A symlinked project spelling reaches the same canonical workspace key.
    let alias = str(scratch, "/alias");
    assert(filesystem_support::symlink("project", alias) == 0);
    var linked: u8[>..] = [];
    let linked_fd = staging::workspace(alias, base, linked);
    assert(linked_fd >= 0);
    assert(linked == first);
    assert(filesystem::close_project(linked_fd) == 0);

    var rejected: u8[>..] = [];
    assert(staging::workspace(project, "relative/cache", rejected) < 0);
    assert(rejected.len == 0);
}

fn test_workspace_lock_scope(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "project");
    let base = str(scratch, "/cache");
    assert(make_dir(base));
    var held_path: u8[>..] = [];
    let held = staging::workspace(project, base, held_path);
    assert(held >= 0);
    var blocked_path: u8[>..] = [];
    let blocked = staging::workspace(project, base, blocked_path);
    assert(blocked < 0);
    assert(staging::contended(blocked));
    let other = filesystem_support::project(scratch, "other");
    var other_path: u8[>..] = [];
    let other_fd = staging::workspace(other, base, other_path);
    assert(other_fd >= 0);
    assert(other_path != held_path);
    assert(filesystem::close_project(other_fd) == 0);
    assert(filesystem::close_project(held) == 0);
    var retry_path: u8[>..] = [];
    let retry = staging::workspace(project, base, retry_path);
    assert(retry >= 0);
    assert(retry_path == held_path);
    assert(filesystem::close_project(retry) == 0);
}

fn test_ephemeral_round_trip(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "project");
    let fd = filesystem::open_project(project);
    assert(fd >= 0);
    let runner = "// goosetest:ephemeral-v1\nfn main() {}\n";
    assert(staging::write_ephemeral(fd, ".goosetest_runner.goose", runner) == 0);
    var text: u8[>..] = [];
    assert(read_file(str(project, "/.goosetest_runner.goose"), text));
    assert(text == runner);
    let build = "// goosetest:ephemeral-v1\nc_sources = [];\n";
    assert(staging::write_ephemeral(fd, ".goosetest_runner.build", build) == 0);
    assert(staging::unlink_ephemeral(fd, ".goosetest_runner.goose") == 0);
    assert(staging::unlink_ephemeral(fd, ".goosetest_runner.build") == 0);
    assert(!file_exists(str(project, "/.goosetest_runner.goose")));
    assert(!file_exists(str(project, "/.goosetest_runner.build")));
    assert(staging::unlink_ephemeral(fd, ".goosetest_runner.goose") == 0);
    assert(filesystem::close_project(fd) == 0);
}

// A stale sentinel-owned file (for example after SIGKILL) is reclaimed, while a user file,
// symlink, or unsupported name is refused and left untouched.
fn test_ephemeral_refusals(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "project");
    let fd = filesystem::open_project(project);
    assert(fd >= 0);
    let target = str(project, "/.goosetest_runner.goose");
    assert(write_file(target, "user content\n"));
    assert(staging::write_ephemeral(fd, ".goosetest_runner.goose",
        "// goosetest:ephemeral-v1\nnew") != 0);
    assert(staging::unlink_ephemeral(fd, ".goosetest_runner.goose") != 0);
    var preserved: u8[>..] = [];
    assert(read_file(target, preserved));
    assert(preserved == "user content\n");
    assert(delete_file(target));

    assert(write_file(str(project, "/.goosetest_runner.build"),
        "// goosetest:ephemeral-v1\nstale\n"));
    assert(staging::write_ephemeral(fd, ".goosetest_runner.build",
        "// goosetest:ephemeral-v1\nfresh\n") == 0);
    assert(staging::write_ephemeral(fd, ".goosetest_runner.build",
        "missing sentinel") != 0);
    assert(staging::write_ephemeral(fd, "runner.goose",
        "// goosetest:ephemeral-v1\n") != 0);
    assert(staging::unlink_ephemeral(fd, "runner.goose") != 0);

    assert(write_file(str(project, "/.goosetest_runner.tmp"),
        "// goosetest:ephemeral-v1\nstale tmp\n"));
    assert(staging::write_ephemeral(fd, ".goosetest_runner.goose",
        "// goosetest:ephemeral-v1\nreclaimed\n") == 0);
    assert(!file_exists(str(project, "/.goosetest_runner.tmp")));

    // A SIGKILL before the sentinel is complete leaves a short temp file; the reserved name
    // is reclaimed on the next write instead of blocking every later run.
    assert(delete_file(target));
    assert(write_file(str(project, "/.goosetest_runner.tmp"), "partial"));
    assert(staging::write_ephemeral(fd, ".goosetest_runner.goose",
        "// goosetest:ephemeral-v1\nafter short tmp\n") == 0);
    assert(!file_exists(str(project, "/.goosetest_runner.tmp")));

    // A hardlink at the reserved name has another owner and is never replaced or deleted.
    assert(write_file(str(project, "/hard-target"), "// goosetest:ephemeral-v1\nshared\n"));
    assert(delete_file(target));
    assert(filesystem_support::hardlink(str(project, "/hard-target"), target) == 0);
    assert(staging::write_ephemeral(fd, ".goosetest_runner.goose",
        "// goosetest:ephemeral-v1\nthrough hardlink\n") != 0);
    assert(staging::unlink_ephemeral(fd, ".goosetest_runner.goose") != 0);
    assert(file_exists(target));
    assert(delete_file(target));
    assert(delete_file(str(project, "/hard-target")));

    assert(write_file(str(project, "/link-target"), "// goosetest:ephemeral-v1\n"));
    assert(filesystem_support::symlink("link-target", target) == 0);
    assert(staging::write_ephemeral(fd, ".goosetest_runner.goose",
        "// goosetest:ephemeral-v1\nthrough link\n") != 0);
    assert(staging::unlink_ephemeral(fd, ".goosetest_runner.goose") != 0);
    assert(file_exists(target));
    assert(staging::unlink_ephemeral(fd, ".goosetest_runner.build") == 0);
    assert(filesystem::close_project(fd) == 0);
}

fn test_cache_reset_and_completion(outer: goosetest::Test&) {
    let scratch = selfhost_support::scratch(outer);
    let project = filesystem_support::project(scratch, "project");
    let base = str(scratch, "/cache");
    assert(make_dir(base));
    var workspace: u8[>..] = [];
    let fd = staging::workspace(project, base, workspace);
    assert(fd >= 0);
    assert(staging::prepare_dirs(workspace[..], "default", "debug", false) == 0);
    let tests = str(workspace, "/default/tests");
    let completion = str(workspace, "/default/completion");
    assert(write_file(tests, "binary"));
    assert(write_file(completion, "0\n"));
    let target_fd = filesystem::open_project(str(workspace, "/default"));
    assert(target_fd >= 0);
    assert(staging::completion_file(completion, 0) == 0);
    assert(staging::completion_file(completion, 1) != 0);
    assert(staging::reset_file(target_fd, "tests") == 0);
    assert(staging::reset_file(target_fd, "completion") == 0);
    assert(!file_exists(tests));
    assert(!file_exists(completion));
    assert(staging::completion_file(completion, 0) != 0);
    assert(staging::reset_file(target_fd, "tests") == 0);
    assert(filesystem::close_project(target_fd) == 0);
    assert(filesystem::close_project(fd) == 0);
}
