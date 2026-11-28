// Stream only data[0].functions records from llvm-cov JSON so export size stays independent of names.
namespace coverage;

import src.coverage.llvm_stream;
import src.coverage.mapping;
import src.coverage.model;

enum ParseError {
    None,
    InvalidLimits,
    Open,
    SymbolLimit,
    NameLimit,
    StorageLimit,
    WarningLimit,
    Malformed,
    ExportLimit
}
struct ParseLimits {
    max_export_bytes: i64 = 268435456,
    max_symbols: i64 = 1000000,
    max_name_bytes: i64 = 4096,
    max_name_storage_bytes: i64 = 8388608,
    max_warnings: i64 = 1024,
    chunk_bytes: i64 = 65536,
}
struct SymbolSpan {
    offset: i64 = 0,
    length: i64 = 0,
    hits: i64 = 0,
}
struct ParseBuffers {
    limits: ParseLimits = ParseLimits {
        ..
    },
    spans: SymbolSpan[>..]&,
    names: u8[>..]&,
    symbols: SymbolCount[>..]&,
    warnings: Warning[>..]&,
    error: ParseError = ParseError.None,
}
struct ParseResult {
    symbols: const SymbolCount[:],
    warnings: const Warning[:],
    error: ParseError = ParseError.None,
}

fn valid_limits(limits: ParseLimits) -> bool {
    return limits.max_export_bytes > 0 && limits.max_symbols > 0 && limits.max_name_bytes > 0
        && limits.max_name_storage_bytes >= limits.max_name_bytes && limits.max_warnings >= 0
        && limits.chunk_bytes > 0 && limits.chunk_bytes <= 1048576;
}

fn fail(buffers: ParseBuffers&, error: ParseError) {
    if buffers.error == ParseError.None {
        buffers.error = error;
    }
}

fn stream_failure(stream: Stream&) -> ParseError {
    if stream.error == StreamError.Open {
        return ParseError.Open;
    }
    if stream.error == StreamError.ExportLimit {
        return ParseError.ExportLimit;
    }
    return ParseError.Malformed;
}

fn parse_hex_digit(value: u8) -> i32 {
    if value >= '0' && value <= '9' {
        return (value as i32) - 48;
    }
    if value >= 'a' && value <= 'f' {
        return (value as i32) - 87;
    }
    if value >= 'A' && value <= 'F' {
        return (value as i32) - 55;
    }
    return -1;
}

fn escaped_byte(value: u8) -> i32 {
    if value == '"' || value == '\\' || value == '/' {
        return value;
    }
    if value == 'b' {
        return 8;
    }
    if value == 'f' {
        return 12;
    }
    if value == 'n' {
        return 10;
    }
    if value == 'r' {
        return 13;
    }
    if value == 't' {
        return 9;
    }
    return -1;
}

fn skip_string(stream: Stream&) -> bool {
    if !stream_expect(stream, '"') {
        return false;
    }
    while true {
        let raw = stream_next(stream);
        if raw < 0 {
            return false;
        }
        let value = raw as u8;
        if value == '"' {
            return true;
        }
        if value < 32 {
            return false;
        }
        if value != '\\' {
            continue;
        }
        let escaped = stream_next(stream);
        if escaped < 0 {
            return false;
        }
        if escaped as u8 == 'u' {
            for index in 0..4 {
                let digit = stream_next(stream);
                if digit < 0 || parse_hex_digit(digit as u8) < 0 {
                    return false;
                }
            }
        } else if escaped_byte(escaped as u8) < 0 {
            return false;
        }
    }
    return false;
}

fn skip_container(stream: Stream&, open: u8, close: u8) -> bool {
    var depth: i64 = 1;
    while depth > 0 {
        let raw = stream_next(stream);
        if raw < 0 {
            return false;
        }
        let value = raw as u8;
        if value == '"' {
            stream_unread(stream, value);
            if !skip_string(stream) {
                return false;
            }
        } else if value == open {
            depth += 1;
        } else if value == close {
            depth -= 1;
        }
    }
    return true;
}

fn number_byte(value: u8) -> bool {
    return value >= '0' && value <= '9' || value == '-' || value == '+' || value == '.' || value == 'e'
        || value == 'E';
}

fn skip_value(stream: Stream&) -> bool {
    let raw = stream_next_non_space(stream);
    if raw < 0 {
        return false;
    }
    let value = raw as u8;
    if value == '"' {
        return skip_string(stream);
    }
    if value == '{' {
        stream_next(stream);
        return skip_container(stream, '{', '}');
    }
    if value == '[' {
        stream_next(stream);
        return skip_container(stream, '[', ']');
    }
    if value == 't' {
        stream_next(stream);
        return stream_expect(stream, 'r') && stream_expect(stream, 'u') && stream_expect(stream, 'e');
    }
    if value == 'f' {
        stream_next(stream);
        return stream_expect(stream, 'a') && stream_expect(stream, 'l') && stream_expect(stream, 's')
            && stream_expect(stream, 'e');
    }
    if value == 'n' {
        stream_next(stream);
        return stream_expect(stream, 'u') && stream_expect(stream, 'l') && stream_expect(stream, 'l');
    }
    if !number_byte(value) {
        return false;
    }
    while true {
        let next = stream_next(stream);
        if next < 0 {
            return false;
        }
        if number_byte(next as u8) {
            continue;
        }
        stream_unread(stream, next as u8);
        return true;
    }
    return false;
}

fn parse_count(stream: Stream&) -> i64 {
    let raw = stream_next_non_space(stream);
    if raw < 0 || raw as u8 < '0' || raw as u8 > '9' {
        return -1;
    }
    var value: i64 = 0;
    var current = stream_next(stream);
    while current >= 0 && current as u8 >= '0' && current as u8 <= '9' {
        let digit = (current as i64) - 48;
        if value > (9223372036854775807 - digit) / 10 {
            return -1;
        }
        value = value * 10 + digit;
        current = stream_next(stream);
    }
    if current < 0 {
        return -1;
    }
    stream_unread(stream, current as u8);
    return value;
}

fn parse_string(stream: Stream&, out: u8[>..]&, limit: i64) -> i64 {
    if !stream_expect(stream, '"') {
        return -1;
    }
    let start = out.len;
    while true {
        let raw = stream_next(stream);
        if raw < 0 {
            return -1;
        }
        let value = raw as u8;
        if value == '"' {
            let length = out.len - start;
            if length <= limit {
                return length;
            }
            return -2;
        }
        if value < 32 {
            return -1;
        }
        if value != '\\' {
            out.push(value);
            if out.len - start > limit {
                return -2;
            }
            continue;
        }
        let escaped = stream_next(stream);
        if escaped < 0 {
            return -1;
        }
        if escaped as u8 == 'u' {
            var code: i64 = 0;
            for index in 0..4 {
                let digit = stream_next(stream);
                if digit < 0 {
                    return -1;
                }
                let hex = parse_hex_digit(digit as u8);
                if hex < 0 {
                    return -1;
                }
                code = code * 16 + hex;
            }
            if code > 127 {
                return -1;
            }
            out.push(code as u8);
        } else {
            let decoded = escaped_byte(escaped as u8);
            if decoded < 0 {
                return -1;
            }
            out.push(decoded as u8);
        }
        if out.len - start > limit {
            return -2;
        }
    }
    return -1;
}

fn read_key(stream: Stream&, key: u8[>..]&) -> bool {
    key.clear();
    if parse_string(stream, key, 64) < 0 {
        return false;
    }
    return stream_expect(stream, ':');
}

fn parse_field_name(stream: Stream&, buffers: ParseBuffers&, offset: i64&, length: i64&) -> bool {
    offset = buffers.names.len;
    length = parse_string(stream, buffers.names, buffers.limits.max_name_bytes);
    if length < 0 {
        if length == -2 {
            fail(buffers, ParseError.NameLimit);
        } else {
            fail(buffers, ParseError.Malformed);
        }
        return false;
    }
    if buffers.names.len > buffers.limits.max_name_storage_bytes {
        fail(buffers, ParseError.StorageLimit);
        return false;
    }
    return true;
}

fn parse_field_count(stream: Stream&, hits: i64&) -> bool {
    hits = parse_count(stream);
    return hits >= 0;
}

fn parse_record(stream: Stream&, buffers: ParseBuffers&) -> bool {
    var name_offset: i64 = -1;
    var name_length: i64 = 0;
    var hits: i64 = -1;
    var has_hits = false;
    var key: u8[>..] = [];
    while true {
        let raw = stream_next_non_space(stream);
        if raw < 0 {
            return false;
        }
        let value = raw as u8;
        if value == '}' {
            stream_next(stream);
            break;
        }
        if value != '"' {
            return false;
        }
        stream_unread(stream, value);
        if !read_key(stream, key) {
            return false;
        }
        if key == "name" {
            if name_offset >= 0 || !parse_field_name(stream, buffers, name_offset, name_length) {
                return false;
            }
        } else if key == "count" {
            if has_hits || !parse_field_count(stream, hits) {
                return false;
            }
            has_hits = true;
        } else if !skip_value(stream) {
            return false;
        }
        let separator = stream_next_non_space(stream);
        if separator < 0 {
            return false;
        }
        let byte = separator as u8;
        if byte == '}' {
            stream_next(stream);
            break;
        }
        if byte != ',' {
            return false;
        }
        stream_next(stream);
    }
    if name_offset < 0 || !has_hits {
        return false;
    }
    if buffers.spans.len >= buffers.limits.max_symbols {
        fail(buffers, ParseError.SymbolLimit);
        return false;
    }
    buffers.spans.push(SymbolSpan {
            offset: name_offset,
            length: name_length,
            hits: hits,
        });
    return true;
}

fn parse_functions(stream: Stream&, buffers: ParseBuffers&) -> bool {
    if !stream_expect(stream, '[') {
        return false;
    }
    var first = true;
    while true {
        var raw = stream_next_non_space(stream);
        if raw < 0 {
            return false;
        }
        if raw as u8 == ']' {
            return true;
        }
        if !first {
            if raw as u8 != ',' {
                return false;
            }
            stream_next(stream);
            raw = stream_next_non_space(stream);
        }
        if raw < 0 || raw as u8 != '{' {
            return false;
        }
        stream_next(stream);
        if !parse_record(stream, buffers) {
            return false;
        }
        first = false;
    }
    return false;
}

fn find_functions(stream: Stream&) -> bool {
    let marker = "\"functions\":[";
    var matched: i64 = 0;
    while matched < marker.len {
        let raw = stream_next(stream);
        if raw < 0 {
            return false;
        }
        let value = raw as u8;
        if value == marker[matched] {
            matched += 1;
        } else if value == marker[0] {
            matched = 1;
        } else {
            matched = 0;
        }
    }
    stream_unread(stream, '[');
    return true;
}

fn finish_symbols(buffers: ParseBuffers&) -> bool {
    for span in buffers.spans {
        buffers.symbols.push(SymbolCount {
                name: buffers.names[span.offset..span.offset + span.length],
                hits: span.hits,
            });
    }
    return true;
}

fn failed(buffers: ParseBuffers&, error: ParseError) -> ParseResult {
    if buffers.error == ParseError.None {
        if error == ParseError.None {
            buffers.error = ParseError.Malformed;
        } else {
            buffers.error = error;
        }
    }
    return ParseResult {
        symbols: buffers.symbols[..],
        warnings: buffers.warnings[..],
        error: buffers.error,
    };
}

fn parse_export(path: const u8[:], buffers: ParseBuffers&) -> ParseResult {
    if !valid_limits(buffers.limits) {
        return failed(buffers, ParseError.InvalidLimits);
    }
    if path.len == 0 {
        return failed(buffers, ParseError.Open);
    }
    var chunk: u8[>..] = [];
    var stream = Stream {
        path: path,
        max_bytes: buffers.limits.max_export_bytes,
        chunk_bytes: buffers.limits.chunk_bytes,
        chunk: copy(chunk),
    };
    if !find_functions(stream) {
        return failed(buffers, stream_failure(stream));
    }
    if !parse_functions(stream, buffers) {
        return failed(buffers, stream_failure(stream));
    }
    finish_symbols(buffers);
    return ParseResult {
        symbols: buffers.symbols[..],
        warnings: buffers.warnings[..],
        error: ParseError.None,
    };
}
