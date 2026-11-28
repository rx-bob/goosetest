// Generation is deterministic and rejects incomplete inputs or exhausted source budgets.
namespace runner_test;

import std;

import goosetest;
import src.discovery.manifest;
import src.discovery.selection;
import src.generation.model;
import src.generation.runner;
import test_support.generation;
import test_support.syntax;

fn test_deterministic_and_limits(outer: goosetest::Test&) {
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, "namespace sample; fn test_x(t: goosetest::Test&) {}");
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                first =>
                generation_support::generate(first, manifest, audit);
                assert(generation::status(first) == 0);
                assert(first.source.len > 0);
                generation_support::with_output() {
                    second =>
                    generation_support::generate(second, manifest, audit);
                    assert(first.source == second.source);
                }
                let exact = generation::Limits {
                    max_source_bytes: first.source.len
                };
                generation_support::with_output(exact) {
                    output =>
                    generation_support::generate(output, manifest, audit);
                    assert(generation::status(output) == 0);
                }
                var below = exact;
                below.max_source_bytes -= 1;
                generation_support::with_output(below) {
                    output =>
                    generation_support::generate(output, manifest, audit);
                    assert(generation::status(output) == 2);
                    assert(output.error.len > 0);
                    assert(output.source.len <= below.max_source_bytes);
                }
            }
        }
    }
}

fn test_single_file_preamble_and_identity(outer: goosetest::Test&) {
    syntax_support::with_manifest() {
        manifest =>
        discovery::set_target_name(manifest, "core");
        syntax_support::parse(manifest, "namespace sample; fn test_x(t: goosetest::Test&) {}");
        assert(discovery::manifest_text(manifest, manifest.cases[0].identity)
            == "core::test/example_test.goose::sample::test_x");
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 0);
                let source = output.source[..];
                assert(source[..26] == "// goosetest:ephemeral-v1\n");
                assert(find(source, "import os;\nimport std;\n\nimport goosetest;\n") >= 0);
                assert(find(source, "import test.example_test;\n") >= 0);
                assert(find(source, "fn gt_case_0(t: goosetest::Test&) {") >= 0);
                assert(find(source, "text.append(\"core::test/example_test.goose\")") >= 0);
                assert(find(source, "goosetest_generated/core/completion") >= 0);
                assert(find(source, "reporting::report(results, 1)") >= 0);
                assert(find(source, "fn gt_run_all() -> i32 {") >= 0);
                assert(find(source, "fn main() {") >= 0);
            }
        }
    }
}

fn test_incomplete(outer: goosetest::Test&) {
    syntax_support::with_manifest() {
        manifest =>
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 2);
                assert(output.source.len == 0);
            }
            syntax_support::parse(manifest, "namespace x; fn test_x(t: goosetest::Test&) {}");
            audit.complete = false;
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 2);
                assert(output.source.len == 0);
            }
        }
    }
}

fn test_filtered_calls_remain(outer: goosetest::Test&) {
    let source = """
namespace sample;
struct Fixture { value: i64 }
fn before_all(t: goosetest::Test&) {}
fn after_all(t: goosetest::Test&) {}
fn before_each(t: goosetest::Test&, f: Fixture&) {}
fn after_each(t: goosetest::Test&, f: Fixture&) {}
fn test_first(t: goosetest::Test&, f: Fixture&) {}
fn test_selected(t: goosetest::Test&) {}
""";
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit, selection::Options {
                        filter: "test_selected",
                        ..
                    }, true);
                assert(generation::status(output) == 0);
                let generated = output.source[..];
                let first = generation_support::case_text(generated, 0);
                let selected = generation_support::case_text(generated, 1);
                assert(find(first, "if false {\n        gt_unselected_0(t);") >= 0);
                assert(find(first, "goosetest::record_filtered(t.results)") >= 0);
                assert(find(first, "sample::Fixture") > find(first, "fn gt_unselected_0"));
                assert(find(first, "sample::before_each(t, fixture)") >= 0);
                assert(find(first, "sample::after_each(t, fixture)") >= 0);
                assert(find(first, "!t.results.fail_fast_stop") >= 0);
                assert(find(selected, "goosetest::not_run_case(t.results, identity, \"fail-fast\")") >= 0);
                assert(find(selected, "if t.suite_active {\n        gt_suite_0_after(t);") >= 0);
                assert(find(generated, "results.fail_fast = true") >= 0);
                assert(find(generated, "report(results, 1)") >= 0);
            }
        }
    }
}

fn test_only_disabled_selected(outer: goosetest::Test&) {
    let source = """
namespace sample;
fn before_all(t: goosetest::Test&) {}
fn after_all(t: goosetest::Test&) {}
fn test_unselected(t: goosetest::Test&) {}
// @Disabled("pending")
fn test_disabled(t: goosetest::Test&) {}
""";
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit, selection::Options {
                        filter: "test_disabled",
                        ..
                    });
                assert(generation::status(output) == 0);
                let generated = output.source[..];
                let first = generation_support::case_text(generated, 0);
                let last = generation_support::case_text(generated, 1);
                assert(find(first, "if false {\n        gt_suite_0_before(t);") >= 0);
                assert(find(last, "if false {\n        gt_suite_0_after(t);") >= 0);
                assert(find(last, "goosetest::skip_case(t.results, identity, reason)") >= 0);
                assert(find(last, "goosetest::not_run_case") < 0);
                assert(find(last, "suite setup failed") < 0);
            }
        }
    }
}

fn test_root_spec_preamble_and_main(outer: goosetest::Test&) {
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, "namespace sample; fn test_x(t: goosetest::Test&) {}");
        generation_support::with_audit() {
            audit =>
            var packages: generation::PackageImport[>..] = [];
            packages.push(generation::PackageImport {
                    name: "zeta",
                    source: "../zeta"
                });
            packages.push(generation::PackageImport {
                    name: "alpha",
                    source: "../alpha"
                });
            packages.push(generation::PackageImport {
                    name: "alpha",
                    source: "../alpha"
                });
            generation_support::with_output() {
                output =>
                generation::generate(output, manifest, audit, generation::RootSpec {
                        packages: packages,
                        goosetest_source: "../runtime",
                        setup: generation::EntryHook {
                            import_path: "support.hooks",
                            namespace_name: "support_hooks",
                            fn_name: "prepare",
                        },
                        teardown: generation::EntryHook {
                            import_path: "support.hooks",
                            namespace_name: "support_hooks",
                            fn_name: "cleanup",
                        },
                        completion_path: "cache/completion",
                        fail_fast: true,
                    });
                assert(generation::status(output) == 0);
                let generated = output.source[..];
                let expected_packages = str(
                    "import alpha from \"../alpha\";\nimport goosetest from \"../runtime\";\n",
                    "import zeta from \"../zeta\";\n");
                assert(find(generated, expected_packages) >= 0);
                assert(find(generated, "import test.example_test;\nimport support.hooks;\n") < 0);
                assert(find(generated, "import support.hooks;\nimport test.example_test;\n") >= 0);
                let hook_import = find(generated, "import support.hooks;\n");
                assert(find(generated[hook_import + 1..], "import support.hooks;\n") < 0);
                assert(find(generated, "results.fail_fast = true;") >= 0);
                assert(find(generated, "cache/completion") >= 0);
                assert(find(generated,
                    "if !support_hooks::prepare() {\n        support_hooks::cleanup();\n        exit(2);\n    }") >= 0);
                assert(find(generated, "if !support_hooks::cleanup() {\n        exit(2);\n    }") >= 0);
            }
        }
    }
}

fn test_test_imports_are_sorted_and_unique(outer: goosetest::Test&) {
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse_path(manifest, "test/zeta_test.goose",
            "namespace zeta_test; fn test_z(t: goosetest::Test&) {}");
        let alpha_source = str("namespace alpha_test; fn test_a(t: goosetest::Test&) {} ",
            "fn test_b(t: goosetest::Test&) {} fn test_c(t: goosetest::Test&) {}");
        syntax_support::parse_path(manifest, "test/alpha_test.goose", alpha_source);
        syntax_support::parse_path(manifest, "test/example_test.goose",
            "namespace sample; fn test_x(t: goosetest::Test&) {}");
        syntax_support::finish(manifest);
        assert(discovery::manifest_status(manifest) == 0);
        assert(manifest.cases.len == 5);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 0);
                let generated = output.source[..];
                assert(find(generated,
                    "import test.alpha_test;\nimport test.example_test;\nimport test.zeta_test;\n") >= 0);
                let first = find(generated, "import test.alpha_test;\n");
                assert(first >= 0);
                assert(find(generated[first + 1..], "import test.alpha_test;\n") < 0);
            }
        }
    }
}

fn test_zero_selection_and_budget(outer: goosetest::Test&) {
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, "namespace sample; fn test_a(t: goosetest::Test&) {}");
        assert(generation::metadata_size(manifest, true) == generation::metadata_size(manifest) + "fail-fast".len);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit, selection::Options {
                        filter: "absent",
                        ..
                    });
                assert(generation::status(output) == 2);
                assert(output.source.len == 0);
                assert(find(output.error[..], "selection matched no cases") >= 0);
            }
        }
    }
}
