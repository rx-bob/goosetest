// One deterministic source buffer replaces the owned generated module tree.
namespace generation;

import std;

import src.discovery.manifest;

struct PackageImport {
    name: const u8[:] = "",
    source: const u8[:] = "",
}
struct EntryHook {
    import_path: const u8[:] = "",
    namespace_name: const u8[:] = "",
    fn_name: const u8[:] = "",
}
struct SeedRoot {
    root: const u8[:] = "",
    seeds: const u8[:] = "",
}
// Everything the authored package root used to declare, minus the executable entry itself.
struct RootSpec {
    packages: const PackageImport[:],
    goosetest_source: const u8[:] = "",
    setup: EntryHook = EntryHook {
    },
    teardown: EntryHook = EntryHook {
    },
    seed_roots: SeedRoot[..64] = [],
    completion_path: const u8[:] = "",
    fail_fast: bool = false,
}
struct Limits {
    max_source_bytes: i64 = 67108864,
}
struct Output {
    source: u8[>..]&,
    error: u8[>..]&,
    limits: Limits,
    complete: bool = false,
    preamble_bytes: i64 = 0,
}

fn new_output(source: u8[>..]&, error: u8[>..]&, limits: Limits = Limits {
    }) -> Output {
    assert(source.len == 0);
    assert(error.len == 0);
    var output = Output {
        source: source,
        error: error,
        limits: limits,
        ..
    };
    if limits.max_source_bytes < 0 {
        fail(output, "", "generation limits must be nonnegative");
    }
    return output;
}

fn fail(output: Output&, path: u8[:], message: u8[:]) {
    if output.error.len > 0 {
        return;
    }
    if path.len == 0 {
        format(output.error, message);
        return;
    }
    format(output.error, path, ": ", message);
}

// A section that would overflow the budget is never appended, so the buffer keeps its bound.
fn append_source(output: Output&, text: u8[:]) {
    if output.error.len > 0 {
        return;
    }
    if text.len > output.limits.max_source_bytes - output.source.len {
        fail(output, "", "max_source_bytes exceeded");
        return;
    }
    output.source.append(text);
}

fn source_identity_path(manifest: discovery::Manifest&, path: u8[:]) -> u8[>..] {
    let target = discovery::manifest_text(manifest, manifest.target_name);
    if target.len == 0 {
        return str(path);
    }
    return str(target, "::", path);
}

fn seed_base_for(spec: RootSpec, suite_path: const u8[:]) -> const u8[:] {
    var best_len: i64 = -1;
    var best_index: i64 = -1;
    for entry, index in spec.seed_roots {
        if suite_path.len > entry.root.len && suite_path[..entry.root.len] == entry.root
            && suite_path[entry.root.len] == '/' && entry.root.len > best_len {
                best_len = entry.root.len;
                best_index = index;
        }
    }
    if best_index >= 0 {
        return spec.seed_roots[best_index].seeds;
    }
    return "testdata/fuzz";
}

fn status(output: Output&) -> i32 {
    if output.complete && output.error.len == 0 {
        return 0;
    }
    return 2;
}
