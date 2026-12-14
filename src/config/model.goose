// Bounded project configuration owns decoded strings and normalized target records.
namespace config;

let MAX_TARGETS = 64;
let MAX_ROOTS = 64;
let MAX_PAIRS = 64;
let MAX_EXCLUSIONS = 256;
let MAX_PACKAGES = 64;

enum JsonKind {
    Object,
    Array,
    String,
    Number,
    True,
    False,
    Null
}

struct JsonToken {
    kind: JsonKind,
    text: Span,
    end: i64,
}

struct Reader {
    source: const u8[:],
    index: i64 = 0,
    text: u8[>..]&,
    tokens: JsonToken[>..]&,
    error: const u8[:] = "",
}

struct Span {
    offset: i64,
    length: i64
}

enum TestKind {
    Unit,
    Integration,
    Fuzz
}

enum MirrorPolicy {
    Off,
    Strict
}

struct TestRoot {
    path: Span,
    kind: TestKind,
    target: i64,
    seeds: Span = Span {
        offset: -1,
        length: 0
    },
}

struct Exclusion {
    path: Span,
    directory: bool,
    target: i64
}

struct MirrorPair {
    source: Span,
    tests: Span,
    target: i64
}

// A package declaration maps one Goose import name to its source directory. Top-level
// declarations carry target -1; a target declaration carries its target index and wins over
// the top-level entry with the same name.
struct Package {
    name: Span,
    source: Span,
    target: i64
}

// Optional target spans use offset -1 when absent. A present value is stored even when it is
// empty, because decoding validates every present value instead of silently dropping it.
struct Target {
    name: Span,
    build: Span,
    setup: Span,
    teardown: Span,
    package_start: i64,
    package_count: i64,
    root_start: i64,
    root_count: i64,
    exclusion_start: i64,
    exclusion_count: i64,
    pair_start: i64,
    pair_count: i64,
    policy: MirrorPolicy,
}

struct Configuration {
    text: u8[>..]&,
    targets: Target[>..]&,
    roots: TestRoot[>..]&,
    exclusions: Exclusion[>..]&,
    pairs: MirrorPair[>..]&,
    packages: Package[>..]&,
    configured: bool = false,
    error: const u8[:] = "",
    field: const u8[:] = "",
}

struct MirrorRange {
    start: i64,
    policy: MirrorPolicy,
    error: bool,
}

fn new_configuration(
    text: u8[>..]&, targets: Target[>..]&, roots: TestRoot[>..]&, exclusions: Exclusion[>..]&,
    pairs: MirrorPair[>..]&, packages: Package[>..]&
) -> Configuration {
    assert(text.len == 0);
    assert(targets.len == 0);
    assert(roots.len == 0);
    assert(exclusions.len == 0);
    assert(pairs.len == 0);
    assert(packages.len == 0);
    return Configuration {
        text: text,
        targets: targets,
        roots: roots,
        exclusions: exclusions,
        pairs: pairs,
        packages: packages,
    };
}

fn text_value(configuration: Configuration&, value: Span) -> const u8[:] {
    return configuration.text[value.offset..value.offset + value.length];
}

fn absent_span() -> Span {
    return Span {
        offset: -1,
        length: 0
    };
}

// Optional fields read as "" when they were not configured. Configured values are validated
// non-empty, so an empty result is unambiguous.
fn optional_text(configuration: Configuration&, value: Span) -> const u8[:] {
    if value.offset < 0 {
        return "";
    }
    return text_value(configuration, value);
}

fn target_build(configuration: Configuration&, target: Target) -> const u8[:] {
    return optional_text(configuration, target.build);
}

fn target_setup(configuration: Configuration&, target: Target) -> const u8[:] {
    return optional_text(configuration, target.setup);
}

fn target_teardown(configuration: Configuration&, target: Target) -> const u8[:] {
    return optional_text(configuration, target.teardown);
}

fn root_seeds(configuration: Configuration&, root: TestRoot) -> const u8[:] {
    let custom = optional_text(configuration, root.seeds);
    if custom.len > 0 {
        return custom;
    }
    return "testdata/fuzz";
}

fn suite_under_root(suite_path: const u8[:], root_path: const u8[:]) -> bool {
    return suite_path.len > root_path.len && suite_path[..root_path.len] == root_path
        && suite_path[root_path.len] == '/';
}

fn fuzz_seeds_for_suite(
    configuration: Configuration&, target_index: i64, suite_path: const u8[:]
) -> const u8[:] {
    if !configuration.configured || target_index < 0 {
        return "testdata/fuzz";
    }
    var best_len: i64 = -1;
    var best_index: i64 = -1;
    for root, index in configuration.roots {
        if root.target != target_index || root.kind != TestKind.Fuzz {
            continue;
        }
        let root_path = text_value(configuration, root.path);
        if suite_under_root(suite_path, root_path) && root_path.len > best_len {
            best_len = root_path.len;
            best_index = index;
        }
    }
    if best_index >= 0 {
        return root_seeds(configuration, configuration.roots[best_index]);
    }
    return "testdata/fuzz";
}

// Top-level packages are decoded before any target, so they form the leading run.
fn top_package_count(configuration: Configuration&) -> i64 {
    var count: i64 = 0;
    for package in configuration.packages {
        if package.target >= 0 {
            break;
        }
        count += 1;
    }
    return count;
}

fn target_package_index(configuration: Configuration&, target_index: i64, name: u8[:]) -> i64 {
    let target = configuration.targets[target_index];
    for index in target.package_start..target.package_start + target.package_count {
        if text_value(configuration, configuration.packages[index].name) == name {
            return index;
        }
    }
    return -1;
}

// Consumers resolve one package through the same precedence everywhere: a target declaration
// wins over the top-level declaration, and an absent name yields "".
fn package_source(configuration: Configuration&, target_index: i64, name: u8[:]) -> const u8[:] {
    if target_index >= 0 {
        let override = target_package_index(configuration, target_index, name);
        if override >= 0 {
            return text_value(configuration, configuration.packages[override].source);
        }
    }
    for index in 0..top_package_count(configuration) {
        if text_value(configuration, configuration.packages[index].name) == name {
            return text_value(configuration, configuration.packages[index].source);
        }
    }
    return "";
}

// Effective packages stay deterministic: top-level declaration order first (with a
// target-level source replacing the top-level source), then target-only declarations in
// their own order.
fn effective_packages(configuration: Configuration&, target_index: i64, out: Package[>..]&) {
    assert(out.len == 0);
    let top = top_package_count(configuration);
    for index in 0..top {
        let base = configuration.packages[index];
        let override = if target_index >= 0 {
            target_package_index(configuration, target_index, text_value(configuration, base.name))
        } else {
            -1
        };
        out.push(if override >= 0 {
            configuration.packages[override]
        } else {
            base
        });
    }
    if target_index < 0 {
        return;
    }
    let target = configuration.targets[target_index];
    for index in target.package_start..target.package_start + target.package_count {
        var shadowed = false;
        for top_index in 0..top {
            if text_value(configuration, configuration.packages[top_index].name)
                == text_value(configuration, configuration.packages[index].name) {
                    shadowed = true;
            }
        }
        if !shadowed {
            out.push(configuration.packages[index]);
        }
    }
}
