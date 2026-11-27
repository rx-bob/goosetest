// Canonical coverage report serialization: fixed field order, escaped text, one trailing newline.
namespace coverage;

import std;

import src.coverage.model;

struct Output {
    bytes: u8[>..]&,
    limit: i64,
    error: Error = Error.None,
}

fn put_byte(out: Output&, value: u8) {
    if out.error != Error.None {
        return;
    }
    if out.bytes.len + 1 > out.limit {
        out.error = Error.OutputLimit;
        return;
    }
    out.bytes.push(value);
}

fn put(out: Output&, text: const u8[:]) {
    if out.error != Error.None {
        return;
    }
    if text.len < 0 || out.bytes.len + text.len > out.limit {
        out.error = Error.OutputLimit;
        return;
    }
    out.bytes.append(text);
}

fn put_integer(out: Output&, value: i64) {
    var text: u8[..32] = [];
    format_int(text, value, 10, 1, ' ');
    put(out, text[..]);
}

fn put_bool(out: Output&, value: bool) {
    put(out, if value {
            "true"
        } else {
            "false"
        });
}

fn hex_digit(value: u8) -> u8 {
    if value < 10 {
        return '0' + value;
    }
    return 'A' + value - 10;
}

fn put_hex_byte(out: Output&, value: u8) {
    put_byte(out, hex_digit(value / 16));
    put_byte(out, hex_digit(value % 16));
}

fn put_escape(out: Output&, value: u8) {
    if value == 34 {
        put(out, "\\\"");
    } else if value == 92 {
        put(out, "\\\\");
    } else if value == 8 {
        put(out, "\\b");
    } else if value == 9 {
        put(out, "\\t");
    } else if value == 10 {
        put(out, "\\n");
    } else if value == 12 {
        put(out, "\\f");
    } else if value == 13 {
        put(out, "\\r");
    } else {
        put(out, "\\u00");
        put_hex_byte(out, value);
    }
}

fn json_safe(value: u8) -> bool {
    return value >= 32 && value < 128 && value != 34 && value != 92 && value != 127;
}

fn utf8_width(value: const u8[:], index: i64) -> i64 {
    let first = value[index]as i64;
    if first < 128 {
        return 1;
    }
    var width = 0;
    var minimum = 0;
    if first >= 0xC2 && first <= 0xDF {
        width = 2;
        minimum = 0x80;
    } else if first >= 0xE0 && first <= 0xEF {
        width = 3;
        minimum = 0x800;
    } else if first >= 0xF0 && first <= 0xF4 {
        width = 4;
        minimum = 0x10000;
    } else {
        return 0;
    }
    if index + width > value.len {
        return 0;
    }
    var codepoint = first & (0x7F >> width);
    var offset = 1;
    while offset < width {
        let byte = value[index + offset]as i64;
        if byte < 0x80 || byte > 0xBF {
            return 0;
        }
        codepoint = (codepoint << 6) | (byte & 0x3F);
        offset += 1;
    }
    if codepoint < minimum || codepoint > 0x10FFFF {
        return 0;
    }
    if codepoint >= 0xD800 && codepoint <= 0xDFFF {
        return 0;
    }
    return width;
}

fn put_text(out: Output&, value: const u8[:]) {
    put_byte(out, 34);
    var index = 0;
    while index < value.len && out.error == Error.None {
        let start = index;
        while index < value.len {
            let byte = value[index];
            if json_safe(byte) {
                index += 1;
                continue;
            }
            if byte >= 128 {
                let width = utf8_width(value, index);
                if width > 0 {
                    index += width;
                    continue;
                }
            }
            break;
        }
        if index > start {
            put(out, value[start..index]);
        }
        if index < value.len {
            put_escape(out, value[index]);
            index += 1;
        }
    }
    put_byte(out, 34);
}

fn put_summary(out: Output&, value: Summary) {
    put(out, "{\"functions\":");
    put_integer(out, value.functions);
    put(out, ",\"covered\":");
    put_integer(out, value.covered);
    put(out, ",\"hits\":");
    put_integer(out, value.hits);
    put(out, ",\"percent\":");
    put(out, percent_text(value.covered, value.functions));
    put_byte(out, '}');
}

fn put_function(out: Output&, value: FunctionCoverage) {
    put(out, "{\"qualified_name\":");
    put_text(out, value.qualified_name);
    put(out, ",\"line\":");
    put_integer(out, value.line);
    put(out, ",\"hits\":");
    put_integer(out, value.hits);
    put(out, ",\"covered\":");
    put_bool(out, value.covered);
    put_byte(out, '}');
}

fn put_functions(out: Output&, values: const FunctionCoverage[:]) {
    put_byte(out, '[');
    var first = true;
    for value in values {
        if !first {
            put_byte(out, ',');
        }
        first = false;
        put_function(out, value);
    }
    put_byte(out, ']');
}

fn put_file(out: Output&, value: FileCoverage) {
    put(out, "{\"path\":");
    put_text(out, value.path);
    put(out, ",\"summary\":");
    put_summary(out, value.summary);
    put(out, ",\"functions\":");
    put_functions(out, value.functions);
    put_byte(out, '}');
}

fn put_files(out: Output&, values: const FileCoverage[:]) {
    put_byte(out, '[');
    var first = true;
    for value in values {
        if !first {
            put_byte(out, ',');
        }
        first = false;
        put_file(out, value);
    }
    put_byte(out, ']');
}

fn put_warning(out: Output&, value: Warning) {
    put(out, "{\"code\":");
    put_text(out, value.code);
    put(out, ",\"target\":");
    put_text(out, value.target);
    put(out, ",\"message\":");
    put_text(out, value.message);
    put_byte(out, '}');
}

fn put_warnings(out: Output&, values: const Warning[:]) {
    put_byte(out, '[');
    var first = true;
    for value in values {
        if !first {
            put_byte(out, ',');
        }
        first = false;
        put_warning(out, value);
    }
    put_byte(out, ']');
}

fn put_target(out: Output&, value: TargetCoverage) {
    put(out, "{\"name\":");
    put_text(out, value.name);
    put(out, ",\"profile\":");
    put_text(out, value.profile);
    put(out, ",\"compiler\":");
    put_text(out, value.compiler);
    put(out, ",\"backend\":");
    put_text(out, backend_text(value.backend));
    put(out, ",\"accuracy\":");
    put_text(out, accuracy_text(value.accuracy));
    put(out, ",\"status\":");
    put_text(out, status_text(value.status));
    put(out, ",\"error\":");
    put_text(out, value.error);
    put(out, ",\"files\":");
    put_files(out, value.files);
    put(out, ",\"summary\":");
    put_summary(out, value.summary);
    put_byte(out, '}');
}

fn put_targets(out: Output&, values: const TargetCoverage[:]) {
    put_byte(out, '[');
    var first = true;
    for value in values {
        if !first {
            put_byte(out, ',');
        }
        first = false;
        put_target(out, value);
    }
    put_byte(out, ']');
}

fn render(report: const Report&, bytes: u8[>..]&, limits: Limits = Limits {
    }) -> Error {
    let validation = validate(report, limits);
    if validation != Error.None {
        return validation;
    }
    var out = Output {
        bytes: bytes,
        limit: limits.max_json_bytes,
        ..
    };
    put(out, "{\"schema_version\":");
    put_integer(out, report.schema_version);
    put(out, ",\"tool\":");
    put_text(out, report.tool);
    put(out, ",\"generated_at\":");
    put_integer(out, report.generated_at);
    put(out, ",\"project\":");
    put_text(out, report.project);
    put(out, ",\"profile\":");
    put_text(out, report.profile);
    put(out, ",\"suite\":");
    put_text(out, report.suite);
    put(out, ",\"filtered\":");
    put_bool(out, report.filtered);
    put(out, ",\"filter\":");
    put_text(out, report.filter);
    put(out, ",\"fail_fast\":");
    put_bool(out, report.fail_fast);
    put(out, ",\"incomplete\":");
    put_bool(out, report.incomplete);
    put(out, ",\"accuracy\":");
    put_text(out, accuracy_text(report.accuracy));
    put(out, ",\"warnings\":");
    put_warnings(out, report.warnings);
    put(out, ",\"summary\":");
    put_summary(out, report.summary);
    put(out, ",\"targets\":");
    put_targets(out, report.targets);
    put(out, ",\"files\":");
    put_files(out, report.files);
    put(out, "}\n");
    if out.error != Error.None {
        return out.error;
    }
    return check_output_bytes(limits, bytes.len);
}

fn string_into(bytes: u8[>..]&, value: const u8[:]) {
    let limits = Limits {
    };
    var out = Output {
        bytes: bytes,
        limit: limits.max_json_bytes,
        ..
    };
    put_text(out, value);
    assert(out.error == Error.None);
}
