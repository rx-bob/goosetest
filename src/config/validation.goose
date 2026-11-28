// Lexical path, hook and package checks shared by config decoding.
namespace config;

import src.config.json;
import src.config.model;
import src.discovery.paths;

let MAX_NAME = discovery::MAX_TARGET_NAME_BYTES;
let MAX_PATH = 4096;

fn valid_target_name(value: u8[:]) -> bool {
    if value.len == 0 || value.len > MAX_NAME || value[0] < 'a' || value[0] > 'z'
        || value == "all" || value == "cache" {
        return false;
    }
    for c in value {
        if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '_' {
            return false;
        }
    }
    return true;
}

// Package names become import segments in the generated root, so they share the compiler's
// identifier rules and reject keywords.
fn valid_package_name(value: u8[:]) -> bool {
    return discovery::import_segment(value);
}

// A Goose module path requires the .goose suffix. Directory exclusions skip the import
// segment rule because they name arbitrary project directories.
fn valid_path(value: u8[:], goose_module: bool = false, directory_exclusion: bool = false) -> bool {
    if value.len == 0 || value.len > MAX_PATH || value[0] == '/' || value[value.len - 1] == '/' {
        return false;
    }
    if goose_module && (value.len <= 6 || value[value.len - 6..] != ".goose") {
        return false;
    }
    if !safe_relative_path(value) {
        return false;
    }
    if directory_exclusion {
        return true;
    }
    var start: i64 = 0;
    for index in 0..value.len + 1 {
        if index == value.len || value[index] == '/' {
            let segment = value[start..index];
            let import_name = if goose_module && index == value.len {
                segment[..segment.len - 6]
            } else if segment.len > 6 && segment[segment.len - 6..] == ".goose" {
                segment[..segment.len - 6]
            } else {
                segment
            };
            if !discovery::import_segment(import_name) {
                return false;
            }
            start = index + 1;
        }
    }
    return true;
}

// Build sidecars are project-relative regular files, never compiler modules, so they must
// stay inside the project without import-segment restrictions.
fn valid_build_path(value: u8[:]) -> bool {
    if value.len <= 6 || value.len > MAX_PATH || value[0] == '/' || value[value.len - 1] == '/'
        || value[value.len - 6..] != ".build" {
        return false;
    }
    return safe_relative_path(value);
}

// Process hooks name one generated call: dot-separated module identifiers, ::, then one
// function identifier. Whitespace and separators cannot appear inside an identifier.
fn valid_hook(value: u8[:]) -> bool {
    if value.len == 0 || value.len > MAX_PATH {
        return false;
    }
    var separator: i64 = -1;
    for index in 0..value.len - 1 {
        if value[index] != ':' || value[index + 1] != ':' {
            continue;
        }
        if separator >= 0 {
            return false;
        }
        separator = index;
    }
    if separator <= 0 || separator + 2 >= value.len {
        return false;
    }
    let module = value[..separator];
    var start: i64 = 0;
    for index in 0..module.len + 1 {
        if index == module.len || module[index] == '.' {
            if !discovery::import_segment(module[start..index]) {
                return false;
            }
            start = index + 1;
        }
    }
    return discovery::import_segment(value[separator + 2..]);
}

// Every configured path stays inside the project: no absolute root, no empty, "." or ".."
// segment, and no backslash or NUL byte that could smuggle a second name.
fn safe_relative_path(value: u8[:]) -> bool {
    var start: i64 = 0;
    for index in 0..value.len + 1 {
        if index == value.len || value[index] == '/' {
            let segment = value[start..index];
            if segment.len == 0 || segment == "." || segment == ".." {
                return false;
            }
            start = index + 1;
        } else if value[index] == 0 || value[index] == '\\' {
            return false;
        }
    }
    return true;
}

fn overlaps(left: u8[:], right: u8[:]) -> bool {
    if equal(left, right) {
        return true;
    }
    if left.len < right.len {
        return right.len > left.len && right[..left.len] == left && right[left.len] == '/';
    }
    return left.len > right.len && left[..right.len] == right && left[right.len] == '/';
}

fn validate_overlaps(configuration: Configuration&) -> bool {
    for i in 0..configuration.roots.len {
        for j in 0..i {
            let left = text_value(configuration, configuration.roots[i].path);
            let right = text_value(configuration, configuration.roots[j].path);
            if overlaps(left, right) {
                configuration.error = "test roots overlap";
                configuration.field = "targets.tests.path";
                return false;
            }
        }
    }
    return true;
}
