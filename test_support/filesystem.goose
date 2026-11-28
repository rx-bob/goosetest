// Test fixtures use an externally owned temporary root, cleaned by the invoking parent.
namespace filesystem_support;

import os;
import std;

import src.discovery.model;

extern fn symlink(target: const u8[:], path: const u8[:]) -> i32 = "gt_test_symlink";

extern fn hardlink(target: const u8[:], path: const u8[:]) -> i32 = "gt_test_hardlink";

extern fn chmod(path: const u8[:], mode: i32) -> i32 = "gt_test_chmod";

extern fn mode(path: const u8[:]) -> i32 = "gt_test_mode";

extern fn unprivileged() -> i32 = "gt_test_unprivileged";

extern fn fd_count() -> i64 = "gt_test_fd_count";

fn project(parent: u8[:], name: u8[:]) -> u8[>..] {
    let root = str(parent, "/", name);
    assert(make_dir(root));
    assert(make_dir(str(root, "/src")));
    assert(make_dir(str(root, "/test")));
    return root;
}

fn directory(root: u8[:], relative: u8[:]) {
    assert(make_dir(str(root, "/", relative)));
}

fn write(root: u8[:], relative: u8[:], content: u8[:]) {
    assert(write_file(str(root, "/", relative), content));
}

fn with_inventory<F>(limits: discovery::Limits = discovery::Limits {
    }) {
    var files: discovery::SourceFile[>..] = [];
    var roots: discovery::RootRecord[>..] = [];
    var exclusions: discovery::ExclusionRule[>..] = [];
    var paths: u8[>..] = [];
    var sources: u8[>..] = [];
    var error_path: u8[>..] = [];
    var buffers = discovery::InventoryBuffers {
        files: files,
        roots: roots,
        exclusions: exclusions,
        paths: paths,
        sources: sources,
        error_path: error_path,
    };
    var inventory = discovery::new_inventory(buffers, limits);
    F(inventory);
}
