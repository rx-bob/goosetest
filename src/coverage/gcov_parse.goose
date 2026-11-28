// Streams gcov JSON function records for project entries; gcov spaces values after colons.
namespace coverage;

import src.coverage.llvm_parse;
import src.coverage.llvm_stream;
import src.coverage.mapping;

enum GcovParseError {
    None,
    InvalidLimits,
    Open,
    SymbolLimit,
    FileLimit,
    NameLimit,
    StorageLimit,
    Malformed,
    Format,
    JsonLimit,
}
struct GcovParseLimits {
    max_json_bytes: i64 = 268435456,
    max_files: i64 = 256,
    max_file_entries: i64 = 4096,
    max_symbols: i64 = 1000000,
    max_name_bytes: i64 = 4096,
    max_name_storage_bytes: i64 = 8388608,
    chunk_bytes: i64 = 65536,
}
struct GcovSymbolSpan {
    offset: i64 = 0,
    length: i64 = 0,
    hits: i64 = 0,
}
struct GcovParseBuffers {
    limits: GcovParseLimits = GcovParseLimits {
        ..
    },
    spans: GcovSymbolSpan[>..]&,
    names: u8[>..]&,
    symbols: SymbolCount[>..]&,
    published: i64 = 0,
    consumed: i64 = 0,
    error: GcovParseError = GcovParseError.None,
}
struct GcovParseResult {
    symbols: const SymbolCount[:],
    error: GcovParseError = GcovParseError.None,
}
struct GcovFormat {
    seen: bool = false,
    supported: bool = false,
}

fn gcov_parse_text(error: GcovParseError) -> const u8[:] {
    match error {
        None => {
            return "";
        },
        InvalidLimits => {
            return "gcov parse limits are invalid";
        },
        Open => {
            return "gcov JSON export is unreadable";
        },
        SymbolLimit => {
            return "gcov function count exceeds the limit";
        },
        FileLimit => {
            return "gcov source file count exceeds the limit";
        },
        NameLimit => {
            return "gcov function name exceeds the byte limit";
        },
        StorageLimit => {
            return "gcov function name storage exceeds the byte limit";
        },
        Malformed => {
            return "gcov JSON export is malformed";
        },
        Format => {
            return "gcov JSON format is unsupported";
        },
        JsonLimit => {
            return "gcov JSON export exceeds the byte limit";
        },
    }
}

fn gcov_parse_limits_valid(limits: GcovParseLimits) -> bool {
    return limits.max_json_bytes > 0 && limits.max_files > 0 && limits.max_file_entries > 0
        && limits.max_symbols > 0
        && limits.max_name_bytes > 0
        && limits.max_name_storage_bytes >= limits.max_name_bytes
        && limits.chunk_bytes > 0 && limits.chunk_bytes <= 1048576;
}

fn gcov_parse_note(buffers: GcovParseBuffers&, error: GcovParseError) {
    if buffers.error == GcovParseError.None {
        buffers.error = error;
    }
}

fn gcov_parse_fail(buffers: GcovParseBuffers&, error: GcovParseError) -> GcovParseResult {
    gcov_parse_note(buffers, error);
    buffers.symbols.clear();
    buffers.published = 0;
    return GcovParseResult {
        symbols: buffers.symbols[..],
        error: buffers.error,
    };
}

fn gcov_stream_error(stream: Stream&) -> GcovParseError {
    if stream.error == StreamError.Open {
        return GcovParseError.Open;
    }
    if stream.error == StreamError.ExportLimit {
        return GcovParseError.JsonLimit;
    }
    return GcovParseError.Malformed;
}

fn gcov_value(stream: Stream&) -> bool {
    return stream_next_non_space(stream) >= 0;
}

fn gcov_parse_format(stream: Stream&, format: GcovFormat&) -> bool {
    var text: u8[>..] = [];
    if !gcov_value(stream) {
        return false;
    }
    let length = parse_string(stream, text, 16);
    if length < 0 {
        return false;
    }
    format.seen = true;
    format.supported = length == 1 && text[0] == '2';
    return true;
}

fn gcov_parse_name(stream: Stream&, buffers: GcovParseBuffers&, offset: i64&,
    length: i64&) -> bool {
    if offset >= 0 {
        return false;
    }
    offset = buffers.names.len;
    if !gcov_value(stream) {
        return false;
    }
    length = parse_string(stream, buffers.names, buffers.limits.max_name_bytes);
    if length < 0 {
        var note = GcovParseError.Malformed;
        if length == -2 {
            note = GcovParseError.NameLimit;
        }
        gcov_parse_note(buffers, note);
        return false;
    }
    if buffers.names.len > buffers.limits.max_name_storage_bytes {
        gcov_parse_note(buffers, GcovParseError.StorageLimit);
        return false;
    }
    return true;
}

fn gcov_parse_function(stream: Stream&, buffers: GcovParseBuffers&) -> bool {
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
            if !gcov_parse_name(stream, buffers, name_offset, name_length) {
                return false;
            }
        } else if key == "execution_count" {
            if has_hits {
                return false;
            }
            hits = parse_count(stream);
            if hits < 0 {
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
        gcov_parse_note(buffers, GcovParseError.SymbolLimit);
        return false;
    }
    buffers.spans.push(GcovSymbolSpan {
            offset: name_offset,
            length: name_length,
            hits: hits,
        });
    return true;
}

fn gcov_parse_functions(stream: Stream&, buffers: GcovParseBuffers&) -> bool {
    if !gcov_value(stream) || !stream_expect(stream, '[') {
        return false;
    }
    var first = true;
    while true {
        var raw = stream_next_non_space(stream);
        if raw < 0 {
            return false;
        }
        if raw as u8 == ']' {
            stream_next(stream);
            return true;
        }
        if !first {
            if raw as u8 != ',' {
                return false;
            }
            stream_next(stream);
            raw = stream_next_non_space(stream);
            if raw < 0 {
                return false;
            }
        }
        if raw as u8 != '{' {
            return false;
        }
        stream_next(stream);
        if !gcov_parse_function(stream, buffers) {
            return false;
        }
        first = false;
    }
    return false;
}

fn gcov_path_suffix(value: const u8[:], suffix: const u8[:]) -> bool {
    return suffix.len > 0 && value.len >= suffix.len
        && value[value.len - suffix.len..] == suffix;
}

fn gcov_entry_selected(path: const u8[:], expected: const u8[:]) -> bool {
    if path.len == 0 {
        return false;
    }
    if path[0] != '/' {
        return true;
    }
    if expected.len == 0 {
        return false;
    }
    return gcov_path_suffix(path, expected) || gcov_path_suffix(expected, path);
}

fn gcov_parse_file(stream: Stream&, buffers: GcovParseBuffers&,
    expected: const u8[:]) -> bool {
    var path: u8[>..] = [];
    var consume = false;
    var key: u8[>..] = [];
    while true {
        let raw = stream_next_non_space(stream);
        if raw < 0 {
            return false;
        }
        let value = raw as u8;
        if value == '}' {
            stream_next(stream);
            return true;
        }
        if value != '"' {
            return false;
        }
        stream_unread(stream, value);
        if !read_key(stream, key) {
            return false;
        }
        if key == "file" {
            if !gcov_value(stream) {
                return false;
            }
            path.clear();
            if parse_string(stream, path, 4096) < 0 {
                return false;
            }
            consume = gcov_entry_selected(path[..], expected);
            if consume {
                if buffers.consumed >= buffers.limits.max_files {
                    gcov_parse_note(buffers, GcovParseError.FileLimit);
                    return false;
                }
                buffers.consumed += 1;
            }
        } else if key == "functions" {
            if consume {
                if !gcov_parse_functions(stream, buffers) {
                    return false;
                }
            } else if !skip_value(stream) {
                return false;
            }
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
            return true;
        }
        if byte != ',' {
            return false;
        }
        stream_next(stream);
    }
    return false;
}

fn gcov_parse_files(stream: Stream&, buffers: GcovParseBuffers&,
    expected: const u8[:]) -> bool {
    if !gcov_value(stream) || !stream_expect(stream, '[') {
        return false;
    }
    var first = true;
    var entries: i64 = 0;
    while true {
        var raw = stream_next_non_space(stream);
        if raw < 0 {
            return false;
        }
        if raw as u8 == ']' {
            stream_next(stream);
            return true;
        }
        if !first {
            if raw as u8 != ',' {
                return false;
            }
            stream_next(stream);
            raw = stream_next_non_space(stream);
            if raw < 0 {
                return false;
            }
        }
        if raw as u8 != '{' {
            return false;
        }
        if entries >= buffers.limits.max_file_entries {
            gcov_parse_note(buffers, GcovParseError.FileLimit);
            return false;
        }
        stream_next(stream);
        if !gcov_parse_file(stream, buffers, expected) {
            return false;
        }
        entries += 1;
        first = false;
    }
    return false;
}

fn gcov_parse_document(stream: Stream&, buffers: GcovParseBuffers&,
    format: GcovFormat&, expected: const u8[:]) -> bool {
    if !stream_expect(stream, '{') {
        return false;
    }
    var key: u8[>..] = [];
    var first = true;
    while true {
        var raw = stream_next_non_space(stream);
        if raw < 0 {
            return false;
        }
        if raw as u8 == '}' {
            stream_next(stream);
            break;
        }
        if !first {
            if raw as u8 != ',' {
                return false;
            }
            stream_next(stream);
            raw = stream_next_non_space(stream);
            if raw < 0 {
                return false;
            }
        }
        if raw as u8 != '"' {
            return false;
        }
        stream_unread(stream, '"');
        if !read_key(stream, key) {
            return false;
        }
        if key == "format_version" {
            if format.seen || !gcov_parse_format(stream, format) {
                return false;
            }
        } else if key == "files" {
            if !gcov_parse_files(stream, buffers, expected) {
                return false;
            }
        } else if !skip_value(stream) {
            return false;
        }
        first = false;
    }
    return stream_next_non_space(stream) < 0 && stream.error == StreamError.None;
}

fn gcov_publish_symbols(buffers: GcovParseBuffers&) {
    while buffers.published < buffers.spans.len {
        let span = buffers.spans[buffers.published];
        buffers.symbols.push(SymbolCount {
                name: buffers.names[span.offset..span.offset + span.length],
                hits: span.hits,
            });
        buffers.published += 1;
    }
}

fn gcov_parse_error(stream: Stream&, buffers: GcovParseBuffers&) -> GcovParseError {
    if buffers.error != GcovParseError.None {
        return buffers.error;
    }
    return gcov_stream_error(stream);
}

fn parse_gcov(path: const u8[:], expected: const u8[:],
    buffers: GcovParseBuffers&) -> GcovParseResult {
    if !gcov_parse_limits_valid(buffers.limits) {
        return gcov_parse_fail(buffers, GcovParseError.InvalidLimits);
    }
    if path.len == 0 {
        return gcov_parse_fail(buffers, GcovParseError.Open);
    }
    buffers.error = GcovParseError.None;
    buffers.consumed = 0;
    var chunk: u8[>..] = [];
    var stream = Stream {
        path: path,
        max_bytes: buffers.limits.max_json_bytes,
        chunk_bytes: buffers.limits.chunk_bytes,
        chunk: copy(chunk),
    };
    var format = GcovFormat {
        ..
    };
    if !gcov_parse_document(stream, buffers, format, expected) {
        return gcov_parse_fail(buffers, gcov_parse_error(stream, buffers));
    }
    if !format.seen || !format.supported {
        return gcov_parse_fail(buffers, GcovParseError.Format);
    }
    gcov_publish_symbols(buffers);
    return GcovParseResult {
        symbols: buffers.symbols[..],
        error: GcovParseError.None,
    };
}
