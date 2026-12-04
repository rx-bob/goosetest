// Coverage source index records top-level Goose functions from compiled files with bounded names and token scans.
namespace coverage;

import std;

import src.coverage.model;
import src.discovery.lexer;
import src.discovery.model;

enum SourceIndexError {
    None,
    InvalidLimits,
    Project,
    Open,
    Inspect,
    Read,
    Close,
    Path,
    FileLimit,
    FileBytes,
    TotalBytes,
    FunctionLimit,
    NameLimit,
    WarningLimit,
    Namespace,
    Syntax,
}
struct SourceFunction {
    qualified_name: discovery::Span,
    match_key: discovery::Span,
    file: const u8[:],
    line: i64,
    duplicate: bool = false,
}
struct SourceHeading {
    at: i64 = 0,
    line: i64 = 0,
    leading: bool = false,
    generic: discovery::Span = discovery::Span {
    },
}
struct SourceIndexLimits {
    syntax: discovery::SyntaxLimits = discovery::SyntaxLimits {
        ..
    },
    max_files: i64 = 4096,
    max_functions: i64 = 65536,
    max_name_bytes: i64 = 4096,
    max_name_storage_bytes: i64 = 67108864,
    max_warnings: i64 = 1024,
}
struct SourceIndexBuffers {
    limits: SourceIndexLimits = SourceIndexLimits {
        ..
    },
    functions: SourceFunction[>..]&,
    names: u8[>..]&,
    warnings: Warning[>..]&,
    error: SourceIndexError = SourceIndexError.None,
    issue: discovery::SyntaxIssue = discovery::SyntaxIssue.None,
    error_file: const u8[:] = "",
    error_line: i64 = 0,
    error_column: i64 = 0,
    scanned_bytes: i64 = 0,
}

fn source_limits_valid(limits: SourceIndexLimits) -> bool {
    if limits.max_files < 0 || limits.max_functions < 0 || limits.max_name_bytes < 0
        || limits.max_name_storage_bytes < 0 || limits.max_warnings < 0 {
        return false;
    }
    return limits.syntax.max_file_bytes >= 0 && limits.syntax.max_total_bytes >= 0
        && limits.syntax.max_tokens >= 0 && limits.syntax.max_nesting >= 0
        && limits.syntax.max_suites >= 0 && limits.syntax.max_cases >= 0
        && limits.syntax.max_text_bytes >= 0;
}

fn source_fail(buffers: SourceIndexBuffers&, error: SourceIndexError, path: const u8[:], line: i64, column: i64) {
    if buffers.error != SourceIndexError.None {
        return;
    }
    buffers.error = error;
    buffers.error_file = path;
    buffers.error_line = line;
    buffers.error_column = column;
}

fn source_syntax(
    buffers: SourceIndexBuffers&, path: const u8[:], location: discovery::SourceLocation,
    issue: discovery::SyntaxIssue
) {
    if buffers.error != SourceIndexError.None {
        return;
    }
    buffers.error = SourceIndexError.Syntax;
    buffers.issue = issue;
    buffers.error_file = path;
    buffers.error_line = location.line;
    buffers.error_column = location.column;
}

fn source_warn(buffers: SourceIndexBuffers&, target: const u8[:], code: const u8[:], message: const u8[:]) {
    if buffers.warnings.len >= buffers.limits.max_warnings {
        source_fail(buffers, SourceIndexError.WarningLimit, target, 0, 0);
        return;
    }
    buffers.warnings.push(Warning {
            code: code,
            target: target,
            message: message
        });
}

fn source_text(source: const u8[:], tokens: const discovery::Token[:], at: i64) -> const u8[:] {
    if at < 0 || at >= tokens.len {
        return "";
    }
    return discovery::token_text(source, tokens[at]);
}

fn source_skip_comments(tokens: const discovery::Token[:], start: i64) -> i64 {
    var at = start;
    while at < tokens.len
        && (tokens[at].kind == discovery::TokenKind.LineComment
        || tokens[at].kind == discovery::TokenKind.BlockComment) {
        at += 1;
    }
    return at;
}

fn source_skip_group(
    tokens: const discovery::Token[:], at: i64, buffers: SourceIndexBuffers&, path: const u8[:]
) -> i64 {
    let mate = tokens[at].mate;
    if mate <= at {
        source_syntax(buffers, path, tokens[at].location, discovery::SyntaxIssue.UnexpectedToken);
        return tokens.len;
    }
    return mate + 1;
}

fn source_skip_generics(
    tokens: const discovery::Token[:], source: const u8[:], start: i64, buffers: SourceIndexBuffers&, path: const u8[:]
) -> i64 {
    var depth = 0;
    var at = start;
    while at < tokens.len {
        let text = source_text(source, tokens, at);
        if text == "<" {
            depth += 1;
        } else if text == ">" {
            depth -= 1;
            if depth == 0 {
                return at + 1;
            }
        }
        at += 1;
    }
    source_syntax(buffers, path, tokens[start].location, discovery::SyntaxIssue.UnexpectedToken);
    return tokens.len;
}

fn source_skip_declaration(
    tokens: const discovery::Token[:], source: const u8[:], start: i64, buffers: SourceIndexBuffers&, path: const u8[:]
) -> i64 {
    var at = start;
    while at < tokens.len {
        let text = source_text(source, tokens, at);
        if text == ";" {
            return at + 1;
        }
        if text == "{" {
            return source_skip_group(tokens, at, buffers, path);
        }
        if text == "(" || text == "[" {
            at = source_skip_group(tokens, at, buffers, path);
        } else {
            at += 1;
        }
    }
    return at;
}

fn source_namespace(
    tokens: const discovery::Token[:], source: const u8[:], file_namespace: u8[>..]&, buffers: SourceIndexBuffers&,
    path: const u8[:], start: i64
) -> i64 {
    var at = source_skip_comments(tokens, start + 1);
    if at >= tokens.len || tokens[at].kind != discovery::TokenKind.Identifier {
        source_syntax(buffers, path, tokens[start].location, discovery::SyntaxIssue.UnexpectedToken);
        return tokens.len;
    }
    let separator = source_skip_comments(tokens, at + 1);
    if source_text(source, tokens, separator) == "=" {
        let target = source_skip_comments(tokens, separator + 1);
        let end = source_skip_comments(tokens, target + 1);
        if target >= tokens.len || tokens[target].kind != discovery::TokenKind.Identifier
            || source_text(source, tokens, end) != ";" {
            source_syntax(buffers, path, tokens[start].location, discovery::SyntaxIssue.UnexpectedToken);
            return tokens.len;
        }
        return end + 1;
    }
    if file_namespace.len > 0 {
        source_fail(buffers, SourceIndexError.Namespace, path, tokens[start].location.line,
            tokens[start].location.column);
        return tokens.len;
    }
    let name = discovery::token_text(source, tokens[at]);
    if name.len > buffers.limits.max_name_bytes {
        source_fail(buffers, SourceIndexError.NameLimit, path, tokens[at].location.line,
            tokens[at].location.column);
        return tokens.len;
    }
    file_namespace.append(name);
    at = separator;
    if at >= tokens.len || source_text(source, tokens, at) != ";" {
        source_syntax(buffers, path, tokens[start].location, discovery::SyntaxIssue.UnexpectedToken);
        return tokens.len;
    }
    return at + 1;
}

fn source_store(buffers: SourceIndexBuffers&, path: const u8[:], value: const u8[:], line: i64) -> discovery::Span {
    if value.len > buffers.limits.max_name_bytes {
        source_fail(buffers, SourceIndexError.NameLimit, path, line, 0);
        return discovery::Span {
        };
    }
    if value.len > buffers.limits.max_name_storage_bytes - buffers.names.len {
        source_fail(buffers, SourceIndexError.NameLimit, path, line, 0);
        return discovery::Span {
        };
    }
    let span = discovery::Span {
        offset: buffers.names.len,
        length: value.len
    };
    buffers.names.append(value);
    return span;
}

fn source_heading(
    tokens: const discovery::Token[:], source: const u8[:], segments: discovery::Span[>..]&,
    buffers: SourceIndexBuffers&, path: const u8[:], start: i64
) -> SourceHeading {
    var heading = SourceHeading {
        at: source_skip_comments(tokens, start + 1)
    };
    if source_text(source, tokens, heading.at) == "::" {
        heading.leading = true;
        heading.at = source_skip_comments(tokens, heading.at + 1);
    }
    while heading.at < tokens.len {
        let token = tokens[heading.at];
        if token.kind != discovery::TokenKind.Identifier {
            source_syntax(buffers, path, token.location, discovery::SyntaxIssue.UnexpectedToken);
            return heading;
        }
        if segments.len == 0 {
            heading.line = token.location.line;
        }
        segments.push(token.span);
        heading.at = source_skip_comments(tokens, heading.at + 1);
        if source_text(source, tokens, heading.at) == "::" {
            heading.at = source_skip_comments(tokens, heading.at + 1);
            continue;
        }
        break;
    }
    if source_text(source, tokens, heading.at) == "<" {
        let open = tokens[heading.at].span.offset;
        heading.at = source_skip_generics(tokens, source, heading.at, buffers, path);
        if buffers.error != SourceIndexError.None {
            return heading;
        }
        let close = tokens[heading.at - 1].span.offset + tokens[heading.at - 1].span.length;
        heading.generic = discovery::Span {
            offset: open,
            length: close - open
        };
    }
    return heading;
}

fn source_add(
    source: const u8[:], file_namespace: const u8[:], path: const u8[:], segments: discovery::Span[>..]&,
    heading: SourceHeading, buffers: SourceIndexBuffers&
) {
    if buffers.functions.len >= buffers.limits.max_functions {
        source_fail(buffers, SourceIndexError.FunctionLimit, path, heading.line, 0);
        return;
    }
    var qualified: u8[>..] = [];
    var key: u8[>..] = [];
    if !heading.leading && segments.len == 1 && file_namespace.len > 0 {
        qualified.append(file_namespace);
        qualified.append("::");
        key.append(file_namespace);
        key.push('_');
    }
    var index = 0;
    while index < segments.len {
        if index > 0 {
            qualified.append("::");
            key.push('_');
        }
        let segment = segments[index];
        let text = source[segment.offset..segment.offset + segment.length];
        qualified.append(text);
        key.append(text);
        index += 1;
    }
    if heading.generic.length > 0 {
        qualified.append(source[heading.generic.offset..heading.generic.offset + heading.generic.length]);
    }
    let qualified_span = source_store(buffers, path, qualified[..], heading.line);
    if buffers.error != SourceIndexError.None {
        return;
    }
    let key_span = source_store(buffers, path, key[..], heading.line);
    if buffers.error != SourceIndexError.None {
        return;
    }
    buffers.functions.push(SourceFunction {
            qualified_name: qualified_span,
            match_key: key_span,
            file: path,
            line: heading.line
        });
}

fn source_function(
    tokens: const discovery::Token[:], source: const u8[:], file_namespace: const u8[:], path: const u8[:],
    buffers: SourceIndexBuffers&, start: i64
) -> i64 {
    var segments: discovery::Span[>..] = [];
    let heading = source_heading(tokens, source, segments, buffers, path, start);
    if buffers.error != SourceIndexError.None {
        return tokens.len;
    }
    var at = source_skip_comments(tokens, heading.at);
    if source_text(source, tokens, at) != "(" {
        source_syntax(buffers, path, tokens[start].location, discovery::SyntaxIssue.UnexpectedToken);
        return tokens.len;
    }
    let close = tokens[at].mate;
    if close <= at {
        source_syntax(buffers, path, tokens[at].location, discovery::SyntaxIssue.UnexpectedToken);
        return tokens.len;
    }
    at = close + 1;
    var terminated = false;
    while at < tokens.len {
        let text = source_text(source, tokens, at);
        if text == "{" {
            at = source_skip_group(tokens, at, buffers, path);
            terminated = true;
            break;
        }
        if text == ";" {
            at += 1;
            terminated = true;
            break;
        }
        at += 1;
    }
    if !terminated {
        source_syntax(buffers, path, tokens[start].location, discovery::SyntaxIssue.UnexpectedToken);
        return tokens.len;
    }
    source_add(source, file_namespace, path, segments, heading, buffers);
    return at;
}

fn source_walk(
    tokens: const discovery::Token[:], source: const u8[:], file_namespace: u8[>..]&, path: const u8[:],
    buffers: SourceIndexBuffers&
) {
    var at = 0;
    var start = true;
    while at < tokens.len && buffers.error == SourceIndexError.None {
        let token = tokens[at];
        if token.kind == discovery::TokenKind.LineComment || token.kind == discovery::TokenKind.BlockComment {
            at += 1;
            continue;
        }
        let text = source_text(source, tokens, at);
        if start {
            if text == "namespace" {
                at = source_namespace(tokens, source, file_namespace, buffers, path, at);
                start = true;
                continue;
            }
            if text == "checkfree" || text == "export" || text == "extern" || text == "simd"
                || text == "inline" || text == "recursive" || text == "root" || text == "reusable" {
                at += 1;
                continue;
            }
            if text == "fn" || text == "thread_fn" {
                at = source_function(tokens, source, file_namespace[..], path, buffers, at);
                start = true;
                continue;
            }
            if text == "{" {
                at = source_skip_group(tokens, at, buffers, path);
                start = true;
                continue;
            }
            if text == ";" {
                at += 1;
                continue;
            }
            if text == "import" || text == "struct" || text == "enum" || text == "type"
                || text == "let" || text == "var" || text == "const" {
                at = source_skip_declaration(tokens, source, at, buffers, path);
                start = true;
                continue;
            }
            if token.kind == discovery::TokenKind.String {
                at += 1;
                continue;
            }
            start = false;
            at += 1;
            continue;
        }
        if text == "{" {
            at = source_skip_group(tokens, at, buffers, path);
            start = true;
        } else if text == ";" {
            at += 1;
            start = true;
        } else {
            at += 1;
        }
    }
}

fn scan_source(path: const u8[:], source: const u8[:], buffers: SourceIndexBuffers&) -> SourceIndexError {
    if buffers.error != SourceIndexError.None {
        return buffers.error;
    }
    if !source_limits_valid(buffers.limits) {
        source_fail(buffers, SourceIndexError.InvalidLimits, path, 0, 0);
        return buffers.error;
    }
    if source.len > buffers.limits.syntax.max_file_bytes {
        source_fail(buffers, SourceIndexError.FileBytes, path, 1, 1);
        return buffers.error;
    }
    if source.len > buffers.limits.syntax.max_total_bytes - buffers.scanned_bytes {
        source_fail(buffers, SourceIndexError.TotalBytes, path, 1, 1);
        return buffers.error;
    }
    buffers.scanned_bytes += source.len;
    var tokens: discovery::Token[>..] = [];
    let error = discovery::lex(source, tokens, buffers.limits.syntax);
    if error.issue != discovery::SyntaxIssue.None {
        source_syntax(buffers, path, error.location, error.issue);
        return buffers.error;
    }
    var file_namespace: u8[>..] = [];
    source_walk(tokens, source, file_namespace, path, buffers);
    return buffers.error;
}
