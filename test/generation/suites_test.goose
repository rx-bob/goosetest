// Lifecycle hooks follow signatures; disabled wrappers retain typed but unreachable calls.
namespace suites_test;

import std;

import goosetest;
import src.discovery.manifest;
import src.generation.model;
import src.generation.runner;
import src.generation.validation;
import test_support.generation;
import test_support.syntax;

fn test_rejections(outer: goosetest::Test&) {
    reject("namespace goosetest_generated; fn test_x(t: goosetest::Test&) {}");
    reject("namespace goosetest_generated_extra; fn test_x(t: goosetest::Test&) {}");
    reject("namespace gt_generated; fn test_x(t: goosetest::Test&) {}");
    assert(!generation::identifier("x; injected"));
    assert(!generation::identifier("namespace"));
    assert(generation::identifier("test_valid"));
}

fn reject(source: u8[:]) {
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        assert(discovery::manifest_status(manifest) == 0);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 2);
                assert(output.source.len == 0);
                assert(output.error.len > 0);
            }
        }
    }
}

fn test_label_limit(outer: goosetest::Test&) {
    var label: u8[>..] = [];
    for index in 0..1025 {
        label.push('a');
    }
    reject(str("namespace x;\n// @DisplayName(\"", label, "\")\nfn test_x(t: goosetest::Test&) {}"));
}

fn test_disabled_reason_limit(outer: goosetest::Test&) {
    var reason: u8[>..] = [];
    for index in 0..1025 {
        reason.push('a');
    }
    reject(str("namespace x;\n// @Disabled(\"", reason, "\")\nfn test_x(t: goosetest::Test&) {}"));
    var exact: u8[>..] = [];
    for index in 0..1024 {
        exact.push('a');
    }
    accept(str("namespace x;\n// @Disabled(\"", exact, "\")\nfn test_x(t: goosetest::Test&) {}"));
}

fn accept(source: u8[:]) {
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        assert(discovery::manifest_status(manifest) == 0);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 0);
            }
        }
    }
}

fn test_fixture_wrappers(outer: goosetest::Test&) {
    let source = """
namespace sample;
struct Fixture { value: i64 }
fn before_each(t: goosetest::Test&, f: Fixture&) {}
fn after_each(f: Fixture&) {}
fn test_fixture(t: goosetest::Test&, f: Fixture&) {}
fn test_plain(t: goosetest::Test&) {}
""";
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        assert(discovery::manifest_status(manifest) == 0);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 0);
                let generated = output.source[..];
                let fixture = generation_support::case_text(generated, 0);
                let plain = generation_support::case_text(generated, 1);
                assert(find(fixture, "goosetest::execute_fixture(t, identity)") >= 0);
                assert(find(fixture, "sample::Fixture {\n            ..\n        }") >= 0);
                assert(find(fixture, "goosetest::run_phase(t, goosetest::Phase.Setup)") >= 0);
                assert(find(fixture, "sample::before_each(t, fixture)") >= 0);
                assert(find(fixture, "sample::test_fixture(t, fixture)") >= 0);
                assert(find(fixture, "sample::after_each(fixture)") >= 0);
                assert(find(fixture, "if t.failures == 0 && !t.results.incomplete") >= 0);
                assert(find(fixture, "Phase.Cleanup") > find(fixture, "Phase.Body"));
                assert(find(plain, "goosetest::execute_case(t, identity)") >= 0);
                assert(find(plain, "sample::test_plain(t)") >= 0);
                assert(find(plain, "Fixture") < 0);
                assert(find(plain, "before_each") < 0);
                assert(find(plain, "after_each") < 0);
                assert(find(plain, "execute_fixture") < 0);
            }
        }
    }
}

fn test_fixture_without_hooks(outer: goosetest::Test&) {
    let source = "namespace sample; struct Fixture {} fn test_fixture(t: goosetest::Test&, f: Fixture&) {}";
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 0);
                let fixture = generation_support::case_text(output.source[..], 0);
                assert(find(fixture, "sample::Fixture") >= 0);
                assert(find(fixture, "Phase.Body") >= 0);
                assert(find(fixture, "Phase.Setup") < 0);
                assert(find(fixture, "Phase.Cleanup") < 0);
            }
        }
    }
}

fn test_fixture_identifier_bounds(outer: goosetest::Test&) {
    var namespace_name: u8[>..] = [];
    var function_name: u8[>..] = [];
    for index in 0..48 {
        namespace_name.push('a');
    }
    function_name.append("test_");
    for index in 0..43 {
        function_name.push('b');
    }
    let source = str("namespace ", namespace_name, "; struct Fixture { value: i64 } fn ", function_name,
        "(t: goosetest::Test&, f: Fixture&) {}");
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 0);
                let generated = generation_support::case_text(output.source[..], 0);
                var column: i64 = 0;
                for byte in generated {
                    if byte == '\n' {
                        column = 0;
                    } else {
                        column += 1;
                        assert(column <= 120);
                    }
                }
                assert(find(generated, "                    t, fixture\n                );") >= 0);
            }
        }
    }
}

fn test_suite_hook_wrappers(outer: goosetest::Test&) {
    let source = """
namespace sample;
struct Fixture { value: i64 }
fn before_all(t: goosetest::Test&) {}
fn after_all() {}
fn test_first(t: goosetest::Test&, f: Fixture&) {}
fn test_middle(t: goosetest::Test&) {}
fn test_last(t: goosetest::Test&) {}
""";
    syntax_support::with_manifest() {
        manifest =>
        syntax_support::parse(manifest, source);
        generation_support::with_audit() {
            audit =>
            generation_support::with_output() {
                output =>
                generation_support::generate(output, manifest, audit);
                assert(generation::status(output) == 0);
                let generated = output.source[..];
                let hooks = generation_support::suite_text(generated, 0);
                let first = generation_support::case_text(generated, 0);
                let middle = generation_support::case_text(generated, 1);
                let last = generation_support::case_text(generated, 2);
                assert(find(first, "t.suite_ready = gt_suite_0_before(t);") >= 0);
                assert(find(hooks, "fn gt_suite_0_before(t: goosetest::Test&) -> bool {") >= 0);
                assert(find(hooks, "sample::before_all(t);") >= 0);
                assert(find(hooks, "Phase.SuiteSetup") >= 0);
                assert(find(hooks, "fn gt_suite_0_after(t: goosetest::Test&) {") >= 0);
                assert(find(hooks, "sample::after_all();") >= 0);
                assert(find(hooks, "Phase.SuiteCleanup") >= 0);
                assert(find(middle, "gt_suite_0_before") < 0);
                assert(find(middle, "gt_suite_0_after") < 0);
                assert(find(middle, "gt_selected_1(t);") >= 0);
                assert(find(last, "if t.suite_active {\n        gt_suite_0_after(t);") >= 0);
                assert(find(last, "t.suite_active = false;") >= 0);
                assert(find(last, "t.suite_ready = true;") >= 0);
                assert(find(first, "suite setup failed") < find(first, "goosetest::execute_fixture"));
                let suite = manifest.suites[0];
                var expected = 2 * (suite.path.length + suite.namespace_name.length);
                expected += "before_all".len + "after_all".len + 3 * "suite setup failed".len;
                for entry in manifest.cases {
                    expected += suite.path.length + suite.namespace_name.length + entry.name.length;
                }
                assert(generation::metadata_size(manifest) == expected);
            }
        }
    }
}
