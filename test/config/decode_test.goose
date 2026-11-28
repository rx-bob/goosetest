// Schema decoding consumes the bounded parser's owned token table.
namespace config_decode_test;

import goosetest;
import src.config.decode;
import src.config.json;
import src.config.model;

fn test_version_and_targets_decode(outer: goosetest::Test&) {
    var text: u8[>..] = [];
    var targets: config::Target[>..] = [];
    var roots: config::TestRoot[>..] = [];
    var exclusions: config::Exclusion[>..] = [];
    var pairs: config::MirrorPair[>..] = [];
    var packages: config::Package[>..] = [];
    var configuration = config::new_configuration(text, targets, roots, exclusions, pairs, packages);
    var tokens: config::JsonToken[>..] = [];
    var reader = config::Reader {
        source: "{\"version\":1,\"packages\":{\"goosetest\":\"../goosetest\"},\"targets\":[{\"name\":\"core\",\"tests\":[{\"path\":\"tests\",\"kind\":\"unit\"}],\"packages\":{\"support\":\"test_support\"},\"build\":\"root.build\",\"setup\":\"test_support.selfhost::prepare\",\"teardown\":\"test_support.selfhost::cleanup\"}]}",
        text: configuration.text,
        tokens: tokens,
    };
    config::parse_document(reader);
    assert(reader.error.len == 0);
    assert(config::decode_configuration(configuration, reader.tokens));
    assert(configuration.targets.len == 1);
    assert(configuration.roots.len == 1);
    assert(configuration.packages.len == 2);
    let target = configuration.targets[0];
    assert(config::target_build(configuration, target) == "root.build");
    assert(config::target_setup(configuration, target) == "test_support.selfhost::prepare");
    assert(config::target_teardown(configuration, target) == "test_support.selfhost::cleanup");
    assert(target.package_count == 1);
    assert(config::package_source(configuration, 0, "goosetest") == "../goosetest");
    assert(config::package_source(configuration, 0, "support") == "test_support");
    assert(config::package_source(configuration, 0, "missing") == "");
}

fn test_retired_entry_is_unknown(outer: goosetest::Test&) {
    decode_failure(
        "{\"version\":1,\"targets\":[{\"name\":\"core\",\"entry\":\"root.goose\",\"tests\":[{\"path\":\"tests\",\"kind\":\"unit\"}]}]}",
        "invalid or unknown target field",
        "targets"
    );
}

fn test_package_object_validation(outer: goosetest::Test&) {
    decode_failure(package_document("[]"), "expected object", "packages");
    decode_failure(package_document("{\"bad-name\":\"src\"}"), "invalid package name", "packages");
    decode_failure(package_document("{\"import\":\"src\"}"), "invalid package name", "packages");
    decode_failure(package_document("{\"goosetest\":\"\"}"), "package source must not be empty",
        "packages");
    decode_failure(package_document("{\"goosetest\":1}"), "expected package source string",
        "packages");
    decode_failure(target_document("\"packages\":{\"bad-name\":\"src\"},"), "invalid package name",
        "targets.packages");
}

fn test_optional_target_fields(outer: goosetest::Test&) {
    decode_failure(target_document("\"build\":7,"), "expected string", "targets.build");
    decode_failure(target_document("\"build\":\"../root.build\","),
        "invalid project-relative build path", "targets.build");
    decode_failure(target_document("\"setup\":\"prepare\","), "invalid setup hook", "targets.setup");
    decode_failure(target_document("\"teardown\":\"support::first::second\","),
        "invalid teardown hook", "targets.teardown");
}

fn decode_failure(source: const u8[:], error: const u8[:], field: const u8[:]) {
    var text: u8[>..] = [];
    var targets: config::Target[>..] = [];
    var roots: config::TestRoot[>..] = [];
    var exclusions: config::Exclusion[>..] = [];
    var pairs: config::MirrorPair[>..] = [];
    var packages: config::Package[>..] = [];
    var configuration = config::new_configuration(text, targets, roots, exclusions, pairs, packages);
    var tokens: config::JsonToken[>..] = [];
    var reader = config::Reader {
        source: source,
        text: configuration.text,
        tokens: tokens,
    };
    config::parse_document(reader);
    assert(reader.error.len == 0);
    assert(!config::decode_configuration(configuration, reader.tokens));
    assert(configuration.error == error);
    assert(configuration.field == field);
}

fn package_document(packages: const u8[:]) -> u8[>..] {
    var output: u8[>..] = [];
    output.append("{\"version\":1,\"packages\":");
    output.append(packages);
    output.append(",\"targets\":[{\"name\":\"core\",\"tests\":[{\"path\":\"tests\",\"kind\":\"unit\"}]}]}");
    return output;
}

fn target_document(fields: const u8[:]) -> u8[>..] {
    var output: u8[>..] = [];
    output.append("{\"version\":1,\"targets\":[{\"name\":\"core\",");
    output.append(fields);
    output.append("\"tests\":[{\"path\":\"tests\",\"kind\":\"unit\"}]}]}");
    return output;
}
