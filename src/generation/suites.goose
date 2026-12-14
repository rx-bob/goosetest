// One bounded helper per case preserves direct calls and original-source metadata.
namespace generation;

import std;

import src.discovery.manifest;
import src.generation.literals;
import src.generation.model;
import src.generation.suite_hooks;
import src.generation.validation;

fn emit_case(
    output: Output&, manifest: discovery::Manifest&, index: i64, executable: bool, selected: bool,
    seed_base: const u8[:] = "testdata/fuzz"
) {
    let entry = manifest.cases[index];
    let suite = manifest.suites[entry.suite_index];
    var out: u8[>..] = [];
    format(out, "// Generated case helper ", index, "; edit the original test source.\n");
    if has_suite_hooks(suite) {
        emit_suite_wrapper(out, manifest, index, executable);
        emit_case_body(out, manifest, index, selected, seed_base);
    } else {
        format(out, "fn gt_case_", index, "(t: goosetest::Test&) {\n");
        emit_case_body(out, manifest, index, selected, seed_base);
    }
    emit_source_helpers(out, manifest, index);
    append_source(output, out);
}

// Unselected and disabled cases keep the whole call path visible behind `if false`.
fn emit_case_body(
    out: u8[>..]&, manifest: discovery::Manifest&, index: i64, selected: bool, seed_base: const u8[:]
) {
    let entry = manifest.cases[index];
    let suite = manifest.suites[entry.suite_index];
    let namespace_name = discovery::manifest_text(manifest, suite.namespace_name);
    let function_name = discovery::manifest_text(manifest, entry.name);
    if !selected {
        format(out, "    if false {\n        gt_unselected_", index, "(t);\n    }\n");
        out.append("    goosetest::record_filtered(t.results);\n}\n\n");
        format(out, "fn gt_unselected_", index, "(t: goosetest::Test&) {\n");
    }
    out.append("    if t.results.incomplete {\n        return;\n    }\n");
    format(out, "    let path = gt_source_", index, "_path();\n");
    format(out, "    let namespace_name = gt_source_", index, "_namespace();\n");
    format(out, "    let function_name = gt_source_", index, "_function();\n");
    format(out, "    let display_name = gt_source_", index, "_display();\n");
    out.append("    let identity = goosetest::CaseIdentity {\n        test_path: path,\n");
    out.append("        namespace_name: namespace_name,\n        function_name: function_name,\n");
    format(out, "        display_name: display_name,\n        declaration_line: ", entry.location.line, ",\n    };\n");
    if entry.disabled {
        emit_disabled_skip(out, index);
    } else if has_suite_hooks(suite) {
        out.append("    if !t.suite_ready {\n");
        out.append("        goosetest::skip_case(t.results, identity, \"suite setup failed\");\n");
        out.append("        return;\n    }\n");
    }
    if !entry.disabled {
        emit_fail_fast(out);
    }
    if entry.is_fuzz {
        emit_fuzz_case(out, seed_base, namespace_name, function_name, entry.uses_context);
    } else if entry.uses_fixture {
        emit_fixture(out, namespace_name, function_name, suite);
    } else {
        format(out, "    goosetest::execute_case(t, identity) {\n        ", namespace_name, "::",
            function_name, "(t);\n    }\n}\n\n");
    }
}

fn emit_fuzz_case(
    out: u8[>..]&, seed_base: const u8[:], namespace_name: u8[:], function_name: u8[:],
    uses_context: bool
) {
    out.append("    goosetest::execute_case(t, identity) {\n");
    format(out, "        gt_fuzz_replay(\"", literal(seed_base), "/", literal(namespace_name), "/",
        literal(function_name), "\") {\n");
    if uses_context {
        format(out, "            seed => ", namespace_name, "::", function_name, "(t, seed)\n");
    } else {
        format(out, "            seed => ", namespace_name, "::", function_name, "(seed)\n");
    }
    out.append("        };\n    }\n}\n\n");
}

fn emit_fail_fast(out: u8[>..]&) {
    out.append("    if t.results.fail_fast_stop {\n");
    out.append("        goosetest::not_run_case(t.results, identity, \"fail-fast\");\n");
    out.append("        return;\n    }\n");
}

// The pinned compiler specializes calls in `if false` before dead-code elimination.
fn emit_disabled_skip(out: u8[>..]&, index: i64) {
    format(out, "    if false {\n        gt_disabled_", index, "(t, identity);\n    }\n");
    format(out, "    let reason = gt_source_", index, "_reason();\n");
    out.append("    goosetest::skip_case(t.results, identity, reason);\n}\n\n");
    format(out, "fn gt_disabled_", index, "(t: goosetest::Test&, identity: goosetest::CaseIdentity) {\n");
}

fn emit_fixture(out: u8[>..]&, namespace_name: u8[:], function_name: u8[:], suite: discovery::Suite) {
    out.append("    goosetest::execute_fixture(t, identity) {\n");
    format(out, "        var fixture = ", namespace_name, "::Fixture {\n            ..\n        };\n");
    if suite.before_each.present {
        emit_each_hook(out, namespace_name, "before_each", "Setup", suite.before_each.uses_context);
    }
    out.append("        if t.failures == 0 && !t.results.incomplete {\n");
    out.append("            goosetest::run_phase(t, goosetest::Phase.Body) {\n");
    if namespace_name.len + function_name.len > 89 {
        format(out, "                ", namespace_name, "::", function_name, "(\n");
        out.append("                    t, fixture\n                );\n");
    } else {
        format(out, "                ", namespace_name, "::", function_name, "(t, fixture);\n");
    }
    out.append("            }\n        }\n");
    if suite.after_each.present {
        emit_each_hook(out, namespace_name, "after_each", "Cleanup", suite.after_each.uses_context);
    }
    out.append("    }\n}\n\n");
}

fn emit_each_hook(out: u8[>..]&, namespace_name: u8[:], name: u8[:], phase: u8[:], context: bool) {
    format(out, "        goosetest::run_phase(t, goosetest::Phase.", phase, ") {\n");
    format(out, "            ", namespace_name, "::", name, "(");
    if context {
        out.append("t, ");
    }
    out.append("fixture);\n        }\n");
}

fn emit_source_helpers(out: u8[>..]&, manifest: discovery::Manifest&, index: i64) {
    let entry = manifest.cases[index];
    let suite = manifest.suites[entry.suite_index];
    let path = discovery::manifest_text(manifest, suite.path);
    emit_text(out, str("gt_source_", index, "_path"), source_identity_path(manifest, path));
    emit_text(out, str("gt_source_", index, "_namespace"), discovery::manifest_text(manifest,
        suite.namespace_name));
    emit_text(out, str("gt_source_", index, "_function"), discovery::manifest_text(manifest, entry.name));
    emit_text(out, str("gt_source_", index, "_display"), discovery::manifest_text(manifest,
        entry.display_name));
    if entry.disabled {
        emit_text(out, str("gt_source_", index, "_reason"), discovery::manifest_text(manifest,
            entry.disabled_reason));
    }
}
