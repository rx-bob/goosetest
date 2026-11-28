// Direct single-buffer generator driver: the parent owns a fresh destination and cleanup.
// argv: <project> <destination> [tiny]; "tiny" caps max_source_bytes at one byte so the
// overflow path can be observed without materializing a 64 MiB suite.

import goosetest from "../..";

import os;
import std;

import goosetest.src.discovery.files;
import goosetest.src.discovery.manifest;
import goosetest.src.discovery.mirror;
import goosetest.src.discovery.model;
import goosetest.src.generation.model;
import goosetest.src.generation.runner;

fn main() {
    assert(arg_count() == 3 || arg_count() == 4);
    var project: u8[>..] = [];
    var destination: u8[>..] = [];
    arg(1, project);
    arg(2, destination);
    var tiny: u8[>..] = [];
    if arg_count() == 4 {
        arg(3, tiny);
    }
    assert(tiny.len == 0 || tiny == "tiny");
    var files: discovery::SourceFile[>..] = [];
    var roots: discovery::RootRecord[>..] = [];
    var exclusions: discovery::ExclusionRule[>..] = [];
    var paths: u8[>..] = [];
    var sources: u8[>..] = [];
    var scan_error: u8[>..] = [];
    var buffers = discovery::InventoryBuffers {
        files: files,
        roots: roots,
        exclusions: exclusions,
        paths: paths,
        sources: sources,
        error_path: scan_error,
    };
    var inventory = discovery::new_inventory(buffers);
    discovery::scan(inventory, project);
    var records: discovery::MirrorRecord[>..] = [];
    var audit = discovery::new_mirror_audit(records);
    var suites: discovery::Suite[>..] = [];
    var cases: discovery::Case[>..] = [];
    var text: u8[>..] = [];
    var syntax_error: u8[>..] = [];
    var manifest = discovery::new_manifest(suites, cases, text, syntax_error);
    discovery::inspect_project(audit, manifest, inventory);
    if discovery::project_status(audit, manifest) != 0 {
        print("invalid project for generation");
        exit(2);
    }
    let limit = if tiny.len > 0 {
        1
    } else {
        67108864
    };
    exit(emit(manifest, audit, destination, limit));
}

fn emit(manifest: discovery::Manifest&, audit: discovery::MirrorAudit&, destination: u8[:],
    limit: i64) -> i32 {
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors, generation::Limits {
            max_source_bytes: limit,
        });
    var packages: generation::PackageImport[>..] = [];
    generation::generate(output, manifest, audit, generation::RootSpec {
            packages: packages,
            completion_path: "completion",
        });
    if generation::status(output) != 0 {
        print(output.error);
        return 2;
    }
    assert(!is_dir(destination));
    assert(!file_exists(destination));
    assert(make_dir(destination));
    assert(write_file(str(destination, "/runner.goose"), output.source[..]));
    print("generated runner.goose for ", manifest.cases.len, " cases");
    return 0;
}
