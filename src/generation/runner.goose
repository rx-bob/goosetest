// One deterministic source file replaces every generated case and dispatch module.
namespace generation;

import std;

import src.discovery.manifest;
import src.discovery.mirror;
import src.discovery.paths;
import src.discovery.selection;
import src.generation.literals;
import src.generation.model;
import src.generation.suite_hooks;
import src.generation.suites;
import src.generation.validation;

let SENTINEL = "// goosetest:ephemeral-v1\n";

fn generate(output: Output&, manifest: discovery::Manifest&, audit: discovery::MirrorAudit&,
    spec: RootSpec, options: selection::Options = selection::Options {}, fail_fast: bool = false) {
        assert(!output.complete);
        assert(output.source.len == 0);
        if discovery::manifest_status(manifest) != 0 || !discovery::mirror_valid(audit) || manifest.cases.len == 0 {
            fail(output, "", "generation requires a complete nonempty audited manifest");
            return;
        }
        validate(output, manifest);
        if output.error.len > 0 {
            return;
        }
        let selected = selection::count(manifest, options);
        if selected == 0 {
            fail(output, "", "selection matched no cases");
            return;
        }
        let effective_fail_fast = spec.fail_fast || fail_fast;
        emit_preamble(output, manifest, spec);
        output.preamble_bytes = output.source.len;
        if output.error.len > 0 {
            return;
        }
        emit_cases(output, manifest, spec, options);
        if output.error.len > 0 {
            return;
        }
        emit_suite_functions(output, manifest);
        if output.error.len > 0 {
            return;
        }
        emit_fuzz_replay_helper(output, manifest);
        if output.error.len > 0 {
            return;
        }
        emit_completion(output);
        if output.error.len > 0 {
            return;
        }
        emit_runner(output, manifest, spec, selected, effective_fail_fast);
        if output.error.len > 0 {
            return;
        }
        emit_main(output, spec);
        output.complete = output.error.len == 0;
    }

// Line one is the ephemeral sentinel; imports resolve from the project root like the old tree.
fn emit_preamble(output: Output&, manifest: discovery::Manifest&, spec: RootSpec) {
    var out: u8[>..] = [];
    out.append(SENTINEL);
    out.append("import os;\nimport std;\n\n");
    emit_package_imports(out, spec);
    if spec.setup.import_path.len > 0 {
        format(out, "import ", spec.setup.import_path, ";\n");
    }
    if spec.teardown.import_path.len > 0 && spec.teardown.import_path != spec.setup.import_path {
        format(out, "import ", spec.teardown.import_path, ";\n");
    }
    emit_test_imports(out, manifest);
    out.push('\n');
    append_source(output, out);
}

// goosetest is always declared, in lexical position, with or without an explicit source.
fn emit_package_imports(out: u8[>..]&, spec: RootSpec) {
    var order: i64[>..] = [];
    for index in 0..spec.packages.len {
        order.push(index);
    }
    sort(order) {
        a,
        b => package_less(spec.packages[a], spec.packages[b])
    };
    var emitted = false;
    var previous: u8[>..] = [];
    for index in order {
        let entry = spec.packages[index];
        if entry.name.len == 0 || entry.name == "goosetest" {
            continue;
        }
        if previous.len > 0 && entry.name == previous {
            continue;
        }
        if !emitted && discovery::bytewise_less("goosetest", entry.name) {
            emit_goosetest_import(out, spec);
            emitted = true;
        }
        format(out, "import ", entry.name, " from \"", literal(entry.source), "\";\n");
        previous.clear();
        previous.append(entry.name);
    }
    if !emitted {
        emit_goosetest_import(out, spec);
    }
}

fn package_less(left: PackageImport, right: PackageImport) -> bool {
    if left.name == right.name {
        return discovery::bytewise_less(left.source, right.source);
    }
    return discovery::bytewise_less(left.name, right.name);
}

fn emit_goosetest_import(out: u8[>..]&, spec: RootSpec) {
    if spec.goosetest_source.len == 0 {
        out.append("import goosetest;\n");
        return;
    }
    format(out, "import goosetest from \"", literal(spec.goosetest_source), "\";\n");
}

// One import per distinct test module, ordered by the generated import path.
fn emit_test_imports(out: u8[>..]&, manifest: discovery::Manifest&) {
    var order: i64[>..] = [];
    for index in 0..manifest.suites.len {
        order.push(index);
    }
    sort(order) {
        a,
        b => discovery::bytewise_less(test_import(manifest, a), test_import(manifest, b))
    };
    var previous: u8[>..] = [];
    for index in order {
        let path = test_import(manifest, index);
        if previous.len > 0 && path == previous {
            continue;
        }
        format(out, "import ", path, ";\n");
        previous.clear();
        previous.append(path);
    }
}

fn test_import(manifest: discovery::Manifest&, suite_index: i64) -> u8[>..] {
    let suite = manifest.suites[suite_index];
    return import_path(discovery::manifest_text(manifest, suite.path));
}

// Each suite range is scanned once for executability and once for emission.
fn emit_cases(
    output: Output&, manifest: discovery::Manifest&, spec: RootSpec, options: selection::Options
) {
    for suite in manifest.suites {
        var executable = false;
        let end = suite.first_case + suite.case_count;
        for index in suite.first_case..end {
            if !manifest.cases[index].disabled && selection::matches(manifest, manifest.cases[index], options) {
                executable = true;
            }
        }
        let seed_base = seed_base_for(spec, discovery::manifest_text(manifest, suite.path));
        for index in suite.first_case..end {
            let selected = selection::matches(manifest, manifest.cases[index], options);
            emit_case(output, manifest, index, executable, selected, seed_base);
            if output.error.len > 0 {
                return;
            }
        }
    }
}

fn has_fuzz_cases(manifest: discovery::Manifest&) -> bool {
    for entry in manifest.cases {
        if entry.is_fuzz {
            return true;
        }
    }
    return false;
}

fn emit_fuzz_replay_helper(output: Output&, manifest: discovery::Manifest&) {
    if !has_fuzz_cases(manifest) {
        return;
    }
    var out: u8[>..] = [];
    out.append("fn gt_bytes_less(left: const u8[:], right: const u8[:]) -> bool {\n");
    out.append("    let limit = if left.len < right.len { left.len } else { right.len };\n");
    out.append("    for i in 0..limit {\n");
    out.append("        if left[i] != right[i] {\n            return left[i] < right[i];\n        }\n");
    out.append("    }\n    return left.len < right.len;\n}\n\n");
    out.append("fn gt_fuzz_replay<F>(seed_dir: const u8[:]) {\n");
    out.append("    F(\"\"[..0]);\n");
    out.append("    var listing: u8[>..] = [];\n");
    out.append("    if !list_dir(seed_dir, listing) {\n        return;\n    }\n");
    out.append("    var names: const u8[:][>..] = [];\n");
    out.append("    var start: i64 = 0;\n");
    out.append("    for byte, index in listing {\n");
    out.append("        if byte == '\\n' {\n");
    out.append("            if index > start {\n                names.push(listing[start..index]);\n            }\n");
    out.append("            start = index + 1;\n        }\n    }\n");
    out.append("    sort(names) { a, b => gt_bytes_less(a, b) };\n");
    out.append("    for name in names {\n");
    out.append("        let path = str(seed_dir, \"/\", name);\n");
    out.append("        var bytes: u8[>..] = [];\n");
    out.append("        if read_file(path, bytes) {\n            F(bytes[..]);\n        }\n");
    out.append("    }\n}\n\n");
    append_source(output, out);
}

fn emit_completion(output: Output&) {
    var out: u8[>..] = [];
    out.append("// Completion evidence is written only after generated execution and reporting return.\n");
    out.append("fn gt_finish_completion(status: i32, completion_path: const u8[:]) -> i32 {\n");
    out.append("    if arg_count() == 2 {\n");
    out.append("        var flag: u8[>..] = [];\n        arg(1, flag);\n");
    out.append("        if flag == \"--goosetest-completion\" {\n");
    out.append("            if !write_file(completion_path, str(status, \"\\n\")) {\n");
    out.append("                write_stderr(\"ERROR: cannot write completion record; run incomplete.\\n\");\n");
    out.append("                return 2;\n");
    out.append("            }\n        }\n    }\n    return status;\n}\n\n");
    append_source(output, out);
}

fn emit_runner(output: Output&, manifest: discovery::Manifest&, spec: RootSpec, selected: i64,
    fail_fast: bool) {
        var out: u8[>..] = [];
        out.append("// One result arena per run; cases execute in manifest order.\n");
        out.append("fn gt_run_all() -> i32 {\n");
        out.append("    var cases: goosetest::CaseResult[>..] = [];\n");
        out.append("    var failures: goosetest::Failure[>..] = [];\n");
        out.append("    var diagnostics: u8[>..] = [];\n");
        out.append("    var metadata: u8[>..] = [];\n");
        out.append("    let limits = goosetest::Limits {\n");
        format(out, "        cases: ", manifest.cases.len, ",\n        metadata_bytes: ",
            metadata_size(manifest, fail_fast), ",\n        ..\n    };\n");
        out.append("    var results = goosetest::new_results(cases, failures, diagnostics, metadata, limits);\n");
        if fail_fast {
            out.append("    results.fail_fast = true;\n");
        }
        out.append("    var t = goosetest::Test {\n        results: results,\n        ..\n    };\n");
        for index in 0..manifest.cases.len {
            format(out, "    gt_case_", index, "(t);\n");
        }
        format(out, "    reporting::report(results, ", selected, ");\n");
        format(out, "    return gt_finish_completion(goosetest::run_status(results), \"",
            literal(spec.completion_path), "\");\n");
        out.append("}\n\n");
        append_source(output, out);
    }

// The configured hooks wrap the whole run; a failed setup still reaches teardown.
fn emit_main(output: Output&, spec: RootSpec) {
    var out: u8[>..] = [];
    out.append("fn main() {\n");
    if spec.setup.import_path.len > 0 {
        format(out, "    if !", spec.setup.namespace_name, "::", spec.setup.fn_name, "() {\n");
        if spec.teardown.import_path.len > 0 {
            format(out, "        ", spec.teardown.namespace_name, "::", spec.teardown.fn_name, "();\n");
        }
        out.append("        exit(2);\n    }\n");
    }
    out.append("    let status = gt_run_all();\n");
    if spec.teardown.import_path.len > 0 {
        format(out, "    if !", spec.teardown.namespace_name, "::", spec.teardown.fn_name, "() {\n");
        out.append("        exit(2);\n    }\n");
    }
    out.append("    exit(status);\n}\n");
    append_source(output, out);
}

fn metadata_size(manifest: discovery::Manifest&, fail_fast: bool = false) -> i64 {
    var total: i64 = 0;
    let target_prefix = if manifest.target_name.length > 0 {
        manifest.target_name.length + 2
    } else {
        0
    };
    for entry in manifest.cases {
        let suite = manifest.suites[entry.suite_index];
        total += suite.path.length + target_prefix + suite.namespace_name.length + entry.name.length
            + entry.display_name.length;
        if entry.disabled {
            total += entry.disabled_reason.length;
        } else if suite.before_all.present {
            total += "suite setup failed".len;
        } else if fail_fast {
            total += "fail-fast".len;
        }
    }
    for suite in manifest.suites {
        if suite.before_all.present {
            total += suite.path.length + target_prefix + suite.namespace_name.length + "before_all".len;
        }
        if suite.after_all.present {
            total += suite.path.length + target_prefix + suite.namespace_name.length + "after_all".len;
        }
    }
    return total;
}
