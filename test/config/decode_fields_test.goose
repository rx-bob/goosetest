// Object field access walks complete nested token spans and rejects unknown keys.
namespace config_decode_fields_test;

import goosetest;
import src.config.decode;
import src.config.decode_fields;
import src.config.json;
import src.config.model;

fn test_member_and_unknown_field_scan(outer: goosetest::Test&) {
    var text: u8[>..] = [];
    var targets: config::Target[>..] = [];
    var roots: config::TestRoot[>..] = [];
    var exclusions: config::Exclusion[>..] = [];
    var pairs: config::MirrorPair[>..] = [];
    var packages: config::Package[>..] = [];
    var configuration = config::new_configuration(text, targets, roots, exclusions, pairs, packages);
    var tokens: config::JsonToken[>..] = [];
    var reader = config::Reader {
        source: "{\"version\":1,\"targets\":[],\"packages\":{\"goosetest\":\"../goosetest\"}}",
        text: configuration.text,
        tokens: tokens,
    };
    config::parse_document(reader);
    assert(config::member(reader.tokens, configuration.text, 0, "version") == 2);
    assert(config::member(reader.tokens, configuration.text, 0, "packages") == 6);
    assert(config::member(reader.tokens, configuration.text, 6, "goosetest") == 8);
    assert(!config::has_unknown(configuration, reader.tokens, 0, config::AllowedFields {
            a: "version",
            b: "targets",
            c: "packages",
            d: "",
            e: ""
        }));
    assert(config::has_unknown(configuration, reader.tokens, 0, config::AllowedFields {
            a: "version",
            b: "targets",
            c: "",
            d: "",
            e: ""
        }));
    assert(config::has_unknown(configuration, reader.tokens, 0, config::AllowedFields {
            a: "version",
            b: "wrong",
            c: "",
            d: "",
            e: ""
        }));
}

fn test_fuzz_root_seeds_decoding(t: goosetest::Test&) {
    var text: u8[>..] = [];
    var targets: config::Target[>..] = [];
    var roots: config::TestRoot[>..] = [];
    var exclusions: config::Exclusion[>..] = [];
    var pairs: config::MirrorPair[>..] = [];
    var packages: config::Package[>..] = [];
    var cfg = config::new_configuration(text, targets, roots, exclusions, pairs, packages);
    var tokens: config::JsonToken[>..] = [];
    var reader = config::Reader {
        source: "{\"version\":1,\"targets\":[{\"name\":\"app\",\"tests\":[{\"path\":\"tests/fuzz\",\"kind\":\"fuzz\",\"seeds\":\"tests/data\"}]}]}",
        text: cfg.text,
        tokens: tokens,
    };
    config::parse_document(reader);
    t.assert_true(config::decode_configuration(cfg, reader.tokens));
    cfg.configured = true;
    t.assert_eq("tests/data", config::fuzz_seeds_for_suite(cfg, 0, "tests/fuzz/wire_fuzz.goose"));
    t.assert_eq("testdata/fuzz", config::fuzz_seeds_for_suite(cfg, 0, "other/wire_fuzz.goose"));

    var bad_text: u8[>..] = [];
    var bad_targets: config::Target[>..] = [];
    var bad_roots: config::TestRoot[>..] = [];
    var bad_exclusions: config::Exclusion[>..] = [];
    var bad_pairs: config::MirrorPair[>..] = [];
    var bad_packages: config::Package[>..] = [];
    var bad = config::new_configuration(bad_text, bad_targets, bad_roots, bad_exclusions, bad_pairs,
        bad_packages);
    var bad_tokens: config::JsonToken[>..] = [];
    var bad_reader = config::Reader {
        source: "{\"version\":1,\"targets\":[{\"name\":\"app\",\"tests\":[{\"path\":\"tests/unit\",\"kind\":\"unit\",\"seeds\":\"tests/data\"}]}]}",
        text: bad.text,
        tokens: bad_tokens,
    };
    config::parse_document(bad_reader);
    t.assert_false(config::decode_configuration(bad, bad_reader.tokens));
    t.assert_true(bad.error.len > 0);
}
