// Bounded output owners, generated-source sections, and a minimal audited syntax input.
namespace generation_support;

import std;

import src.discovery.manifest;
import src.discovery.mirror;
import src.discovery.selection;
import src.generation.model;

fn with_output<F>(limits: generation::Limits = generation::Limits {
    }) {
    var source: u8[>..] = [];
    var errors: u8[>..] = [];
    var output = generation::new_output(source, errors, limits);
    F(output);
}

fn with_audit<F>() {
    var records: discovery::MirrorRecord[>..] = [];
    var audit = discovery::new_mirror_audit(records);
    audit.complete = true;
    F(audit);
}

// Assemble the root the CLI will supply once target hooks are configured.
fn generate(output: generation::Output&, manifest: discovery::Manifest&, audit: discovery::MirrorAudit&,
    options: selection::Options = selection::Options {
    }, fail_fast: bool = false, completion: u8[:] = "") {
    var packages: generation::PackageImport[>..] = [];
    var completion_path: u8[>..] = [];
    if completion.len == 0 {
        completion_path.append(default_completion(manifest));
    } else {
        completion_path.append(completion);
    }
    generation::generate(output, manifest, audit, generation::RootSpec {
            packages: packages,
            completion_path: completion_path,
        }, options, fail_fast);
}

fn default_completion(manifest: discovery::Manifest&) -> u8[>..] {
    let target = discovery::manifest_text(manifest, manifest.target_name);
    if target.len == 0 {
        return "goosetest_generated/completion";
    }
    return str("goosetest_generated/", target, "/completion");
}

// One case section ends where the next case section or the shared epilogue begins.
fn case_text(source: u8[:], index: i64) -> const u8[:] {
    let marker = str("// Generated case helper ", index, ";");
    let at = find(source, marker);
    assert(at >= 0);
    let start = at + marker.len;
    let next = find(source[start..], "// Generated case helper ");
    if next >= 0 {
        return source[start..start + next];
    }
    let end = find(source[start..], "fn gt_finish_completion");
    assert(end > 0);
    return source[start..start + end];
}

fn suite_text(source: u8[:], index: i64) -> const u8[:] {
    let marker = str("fn gt_suite_", index, "_path()");
    let at = find(source, marker);
    assert(at >= 0);
    let end = find(source[at..], "fn gt_finish_completion");
    assert(end > 0);
    return source[at..at + end];
}
