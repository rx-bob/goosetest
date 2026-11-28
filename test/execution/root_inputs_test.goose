// Zero-root inputs: declared packages win over main.goose, and hooks split into one call.
namespace root_inputs_test;

import std;

import goosetest;
import src.config.load;
import src.config.model;
import src.discovery.project_imports;
import src.execution.root_inputs;
import test_support.filesystem;
import test_support.selfhost;

fn test_hook_split(outer: goosetest::Test&) {
    let hook = root_inputs::hook("test_support.selfhost::prepare");
    assert(hook.import_path == "test_support.selfhost");
    assert(hook.namespace_name == "selfhost");
    assert(hook.fn_name == "prepare");

    let bare = root_inputs::hook("selfhost::cleanup");
    assert(bare.import_path == "selfhost");
    assert(bare.namespace_name == "selfhost");
    assert(bare.fn_name == "cleanup");

    let missing = root_inputs::hook("selfhost.prepare");
    assert(missing.import_path.len == 0);
    assert(missing.namespace_name.len == 0);
    assert(missing.fn_name.len == 0);
}

fn test_merge_precedence(outer: goosetest::Test&) {
    let root = filesystem_support::project(selfhost_support::scratch(outer), "zero_root_inputs");
    filesystem_support::directory(root, "test");
    filesystem_support::write(root, "test/a_test.goose", "namespace a_test;\n");
    filesystem_support::write(root, "main.goose", str(
        "import shared from \"harvested_shared\";\n",
        "import extra from \"harvested_extra\";\n",
        "fn main() {}\n"));
    filesystem_support::write(root, "goosetest.json", str(
        "{\"version\":1,\"packages\":{\"shared\":\"declared_shared\",\"top\":\"declared_top\"},",
        "\"targets\":[{\"name\":\"core\",\"packages\":{\"shared\":\"target_shared\"},",
        "\"tests\":[{\"path\":\"test\",\"kind\":\"unit\"}],",
        "\"mirror\":{\"policy\":\"off\",\"pairs\":[]}}]}"));

    var text: u8[>..] = [];
    var targets: config::Target[>..] = [];
    var roots: config::TestRoot[>..] = [];
    var exclusions: config::Exclusion[>..] = [];
    var pairs: config::MirrorPair[>..] = [];
    var package_spans: config::Package[>..] = [];
    var configuration = config::new_configuration(text, targets, roots, exclusions, pairs,
        package_spans);
    assert(config::load(configuration, root) == 0);
    assert(configuration.configured);
    assert(configuration.targets.len == 1);

    var harvested_packages: project_imports::Package[>..] = [];
    var harvested_text: u8[>..] = [];
    var main_build: u8[>..] = [];
    var buffers = project_imports::Buffers {
        packages: harvested_packages,
        texts: harvested_text,
        main_build: main_build,
    };
    var imports = project_imports::new_imports(buffers);
    project_imports::harvest(imports, root);
    assert(project_imports::status(imports) == 0);
    assert(imports.packages.len == 2);

    var merged: root_inputs::Package[>..] = [];
    assert(root_inputs::merge_packages(configuration, 0, imports, merged));
    assert(merged.len == 3);
    assert(source_of(merged, "shared") == "target_shared");
    assert(source_of(merged, "top") == "declared_top");
    assert(source_of(merged, "extra") == "harvested_extra");
    assert(source_of(merged, "harvested_shared") == "");
    assert(source_of(merged, "missing") == "");
}

fn source_of(packages: root_inputs::Package[:], name: const u8[:]) -> const u8[:] {
    for entry in packages {
        if entry.name == name {
            return entry.source;
        }
    }
    return "";
}
