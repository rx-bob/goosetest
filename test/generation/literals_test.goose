// Literal encoding preserves bytes while preventing source injection.
namespace literals_test;

import goosetest;
import src.generation.literals;

fn test_bytes(outer: goosetest::Test&) {
    assert(generation::encoded_byte('"') == "\\\"");
    assert(generation::encoded_byte('\\') == "\\\\");
    assert(generation::encoded_byte('\n') == "\\x0A");
    assert(generation::encoded_byte(0) == "\\x00");
    assert(generation::encoded_byte(255) == "\\xFF");
    assert(generation::encoded_byte('A') == "A");
}

fn test_literal_encoding(outer: goosetest::Test&) {
    assert(generation::literal("") == "");
    assert(generation::literal("plain") == "plain");
    assert(generation::literal("a\"b\\c") == "a\\\"b\\\\c");
    var input: u8[>..] = [];
    input.append("line");
    input.push('\n');
    input.push(0);
    input.push(0xC3);
    input.push(0xA9);
    input.push(255);
    assert(generation::literal(input) == "line\\x0A\\x00\\xC3\\xA9\\xFF");
}

// Every emitted byte is either plain printable text or a complete two- to four-byte escape.
fn test_literal_stays_lexical(outer: goosetest::Test&) {
    var hostile: u8[>..] = [];
    for index in 0..1024 {
        if index % 3 == 0 {
            hostile.push('"');
        } else if index % 3 == 1 {
            hostile.push('\\');
        } else {
            hostile.push(0);
        }
    }
    let escaped = generation::literal(hostile);
    assert(escaped.len > hostile.len);
    var index: i64 = 0;
    while index < escaped.len {
        let byte = escaped[index];
        if byte == '\\' {
            index += 1;
            assert(index < escaped.len);
            if escaped[index] == 'x' {
                assert(index + 2 < escaped.len);
                index += 3;
            } else {
                assert(escaped[index] == '"' || escaped[index] == '\\');
                index += 1;
            }
        } else {
            assert(byte >= 32);
            assert(byte < 127);
            index += 1;
        }
    }
}

fn test_function_bounds(outer: goosetest::Test&) {
    var value: u8[>..] = [];
    for index in 0..1024 {
        value.push(0);
    }
    var out: u8[>..] = [];
    generation::emit_text(out, "text", value);
    var lines: i64 = 0;
    var column: i64 = 0;
    for byte in out {
        if byte == '\n' {
            lines += 1;
            column = 0;
        } else {
            column += 1;
            assert(column <= 120);
        }
    }
    assert(lines <= 70);
}
