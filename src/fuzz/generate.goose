// Ephemeral libFuzzer entry generator exporting goosetest_fuzz_one without main.
namespace fuzz;

import std;

import src.discovery.manifest;
import src.generation.literals;
import src.generation.model;
import src.generation.runner;
import src.generation.validation;

fn generate_entry(
    output: generation::Output&, manifest: discovery::Manifest&, case_index: i64,
    spec: generation::RootSpec
) {
    assert(!output.complete);
    assert(output.source.len == 0);
    if case_index < 0 || case_index >= manifest.cases.len {
        generation::fail(output, "", "invalid fuzz case index");
        return;
    }
    let entry = manifest.cases[case_index];
    if !entry.is_fuzz {
        generation::fail(output, "", "selected case is not a fuzz target");
        return;
    }
    generation::validate(output, manifest);
    if output.error.len > 0 {
        return;
    }
    emit_fuzz_preamble(output, manifest, entry.suite_index, spec);
    if output.error.len > 0 {
        return;
    }
    emit_fuzz_export(output, manifest, case_index);
    output.complete = output.error.len == 0;
}

fn emit_fuzz_preamble(
    output: generation::Output&, manifest: discovery::Manifest&, suite_index: i64,
    spec: generation::RootSpec
) {
    var out: u8[>..] = [];
    out.append(generation::SENTINEL);
    out.append("import os;\nimport std;\n\n");
    generation::emit_package_imports(out, spec);
    let suite = manifest.suites[suite_index];
    let module_path = generation::import_path(discovery::manifest_text(manifest, suite.path));
    format(out, "import ", module_path, ";\n\n");
    generation::append_source(output, out);
}

fn emit_fuzz_export(output: generation::Output&, manifest: discovery::Manifest&, case_index: i64) {
    let entry = manifest.cases[case_index];
    let suite = manifest.suites[entry.suite_index];
    let namespace_name = discovery::manifest_text(manifest, suite.namespace_name);
    let function_name = discovery::manifest_text(manifest, entry.name);
    var out: u8[>..] = [];
    emit_cold_suite_refs(out, manifest, entry.suite_index, case_index);
    out.append("export fn goosetest_fuzz_one(data: const u8[:]) {\n");
    if !entry.uses_context {
        format(out, "    ", namespace_name, "::", function_name, "(data);\n}\n");
        generation::append_source(output, out);
        return;
    }
    let path = generation::source_identity_path(manifest, discovery::manifest_text(manifest, suite.path));
    let display = discovery::manifest_text(manifest, entry.display_name);
    let meta_bytes = path.len + namespace_name.len + function_name.len + display.len + 128;
    out.append("    var cases: goosetest::CaseResult[>..] = [];\n");
    out.append("    var failures: goosetest::Failure[>..] = [];\n");
    out.append("    var diagnostics: u8[>..] = [];\n");
    out.append("    var metadata: u8[>..] = [];\n");
    format(out, "    let limits = goosetest::Limits {\n        cases: 1,\n        metadata_bytes: ",
        meta_bytes, ",\n        ..\n    };\n");
    out.append("    var results = goosetest::new_results(cases, failures, diagnostics, metadata, limits);\n");
    out.append("    var t = goosetest::Test {\n        results: results,\n        ..\n    };\n");
    out.append("    let identity = goosetest::CaseIdentity {\n");
    format(out, "        test_path: \"", generation::literal(path), "\",\n");
    format(out, "        namespace_name: \"", generation::literal(namespace_name), "\",\n");
    format(out, "        function_name: \"", generation::literal(function_name), "\",\n");
    format(out, "        display_name: \"", generation::literal(display), "\",\n");
    format(out, "        declaration_line: ", entry.location.line, ",\n    };\n");
    out.append("    goosetest::execute_case(t, identity) {\n");
    format(out, "        ", namespace_name, "::", function_name, "(t, data);\n");
    out.append("    }\n");
    out.append("    if results.totals.failed > 0 {\n");
    out.append("        reporting::report(results, 1);\n");
    out.append("        abort(\"goosetest fuzz assertion failed\");\n");
    out.append("    }\n}\n");
    generation::append_source(output, out);
}

// Goose requires every compiled function using `return from goosetest::run_case` to have a
// statically reachable run_case ancestor, even when only one fuzz case in the file is targeted.
fn emit_cold_suite_refs(
    out: u8[>..]&, manifest: discovery::Manifest&, suite_index: i64, active_case: i64
) {
    let suite = manifest.suites[suite_index];
    let ns = discovery::manifest_text(manifest, suite.namespace_name);
    var needed = false;
    for index in suite.first_case..suite.first_case + suite.case_count {
        if index != active_case && manifest.cases[index].uses_context {
            needed = true;
        }
    }
    if !needed && !suite.before_all.present && !suite.after_all.present
        && !suite.before_each.present && !suite.after_each.present {
            return;
    }
    out.append("fn gt_fuzz_cold_refs(t: goosetest::Test&) {\n");
    out.append("    if false {\n");
    out.append("        goosetest::run_case(t) {\n");
    if suite.has_fixture {
        format(out, "            var fixture = ", ns, "::Fixture {\n                ..\n            };\n");
    }
    for index in suite.first_case..suite.first_case + suite.case_count {
        let entry = manifest.cases[index];
        if index == active_case || !entry.uses_context {
            continue;
        }
        let fn_name = discovery::manifest_text(manifest, entry.name);
        if entry.is_fuzz {
            format(out, "            ", ns, "::", fn_name, "(t, \"\"[..0]);\n");
        } else if entry.uses_fixture {
            format(out, "            ", ns, "::", fn_name, "(t, fixture);\n");
        } else {
            format(out, "            ", ns, "::", fn_name, "(t);\n");
        }
    }
    emit_cold_hook_refs(out, ns, suite);
    out.append("        }\n    }\n}\n\n");
}

fn emit_cold_hook_refs(out: u8[>..]&, ns: const u8[:], suite: discovery::Suite) {
    if suite.before_all.present && suite.before_all.uses_context {
        format(out, "            ", ns, "::before_all(t);\n");
    }
    if suite.after_all.present && suite.after_all.uses_context {
        format(out, "            ", ns, "::after_all(t);\n");
    }
    if suite.before_each.present && suite.before_each.uses_context {
        format(out, "            ", ns, "::before_each(t, fixture);\n");
    }
    if suite.after_each.present && suite.after_each.uses_context {
        format(out, "            ", ns, "::after_each(t, fixture);\n");
    }
}
