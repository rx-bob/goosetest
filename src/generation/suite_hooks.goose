// Suite hooks surround contiguous case helpers without introducing shared fixtures.
namespace generation;

import std;

import src.discovery.manifest;
import src.generation.literals;
import src.generation.model;

fn has_suite_hooks(suite: discovery::Suite) -> bool {
    return suite.before_all.present || suite.after_all.present;
}

fn emit_suite_wrapper(out: u8[>..]&, manifest: discovery::Manifest&, index: i64, executable: bool) {
    let entry = manifest.cases[index];
    let suite_index = entry.suite_index;
    let suite = manifest.suites[suite_index];
    let first = index == suite.first_case;
    let last = index + 1 == suite.first_case + suite.case_count;
    format(out, "fn gt_case_", index, "(t: goosetest::Test&) {\n");
    if !executable {
        emit_disabled_suite(out, suite, suite_index, index, first, last);
    } else {
        if first {
            out.append("    t.suite_active = false;\n    t.suite_ready = true;\n");
            out.append("    if !t.results.incomplete && !t.results.fail_fast_stop {\n");
            out.append("        t.suite_active = true;\n");
            if suite.before_all.present {
                format(out, "        t.suite_ready = gt_suite_", suite_index, "_before(t);\n");
            }
            out.append("    }\n");
        }
        format(out, "    gt_selected_", index, "(t);\n");
        if last {
            if suite.after_all.present {
                format(out, "    if t.suite_active {\n        gt_suite_", suite_index, "_after(t);\n    }\n");
            }
            out.append("    t.suite_active = false;\n    t.suite_ready = true;\n");
        }
    }
    out.append("}\n\n");
    format(out, "fn gt_selected_", index, "(t: goosetest::Test&) {\n");
}

// Keep hook calls checked even when the suite has no executable cases.
fn emit_disabled_suite(out: u8[>..]&, suite: discovery::Suite, suite_index: i64, index: i64,
    first: bool, last: bool) {
    if first && suite.before_all.present {
        format(out, "    if false {\n        gt_suite_", suite_index, "_before(t);\n    }\n");
    }
    format(out, "    gt_selected_", index, "(t);\n");
    if last && suite.after_all.present {
        format(out, "    if false {\n        gt_suite_", suite_index, "_after(t);\n    }\n");
    }
}

fn emit_suite_functions(output: Output&, manifest: discovery::Manifest&) {
    for suite_index in 0..manifest.suites.len {
        let suite = manifest.suites[suite_index];
        if suite.case_count == 0 || !has_suite_hooks(suite) {
            continue;
        }
        let namespace_name = discovery::manifest_text(manifest, suite.namespace_name);
        let path = discovery::manifest_text(manifest, suite.path);
        var out: u8[>..] = [];
        emit_text(out, str("gt_suite_", suite_index, "_path"), source_identity_path(manifest, path));
        emit_text(out, str("gt_suite_", suite_index, "_namespace"), namespace_name);
        if suite.before_all.present {
            emit_suite_hook(out, suite_index, namespace_name, suite.before_all, true);
        }
        if suite.after_all.present {
            emit_suite_hook(out, suite_index, namespace_name, suite.after_all, false);
        }
        append_source(output, out);
        if output.error.len > 0 {
            return;
        }
    }
}

fn emit_suite_hook(out: u8[>..]&, suite_index: i64, namespace_name: u8[:], hook: discovery::Hook,
    setup: bool) {
    let name: const u8[:] = if setup {
        "before_all"
    } else {
        "after_all"
    };
    let suffix: const u8[:] = if setup {
        "before"
    } else {
        "after"
    };
    let phase: const u8[:] = if setup {
        "SuiteSetup"
    } else {
        "SuiteCleanup"
    };
    format(out, "fn gt_suite_", suite_index, "_", suffix, "(t: goosetest::Test&)");
    if setup {
        out.append(" -> bool");
    }
    out.append(" {\n");
    format(out, "    let path = gt_suite_", suite_index, "_path();\n");
    format(out, "    let namespace_name = gt_suite_", suite_index, "_namespace();\n");
    out.append("    let identity = goosetest::CaseIdentity {\n        test_path: path,\n");
    out.append("        namespace_name: namespace_name,\n");
    format(out, "        function_name: \"", name, "\",\n        declaration_line: ", hook.location.line,
        ",\n");
    out.append("        ..\n    };\n    ");
    if setup {
        out.append("let ready = ");
    }
    format(out, "goosetest::run_suite_hook(t, identity, goosetest::Phase.", phase, ") {\n");
    format(out, "        ", namespace_name, "::", name, "(");
    if hook.uses_context {
        out.append("t");
    }
    out.append(");\n    }");
    if setup {
        out.append(";\n    return ready;");
    }
    out.append("\n}\n\n");
}
