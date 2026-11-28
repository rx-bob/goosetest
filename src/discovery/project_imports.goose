// Zero-root project discovery: harvest package imports from main.goose, detect main.build.
namespace project_imports;

import src.discovery.lexer;
import src.discovery.model;
import src.discovery.paths;
import src.platform.filesystem;

let MAX_PACKAGES = 64;
let MAX_FILE_BYTES = 1048576;
let MAX_TEXT_BYTES = 65536;
let FACADE: const u8[:] = "main.goose";
let SIDECAR: const u8[:] = "main.build";

// A package source stays a Span into the owned text arena, so a caller can hand both
// strings to the compiler verbatim without re-parsing.
struct Package {
    name: discovery::Span,
    source: discovery::Span,
}

enum Issue {
    None,
    OpenProject,
    CloseProject,
    FacadeSymlink,
    FacadeSpecial,
    FacadeSize,
    FacadeRead,
    FacadeLex,
    SidecarSymlink,
    SidecarSpecial,
    SidecarSize,
    SidecarRead,
    InvalidDeclaration,
    PackageLimit,
    TextLimit,
    DuplicatePackage,
}

// Buffers are caller-owned and must start empty: harvest never allocates its own arenas.
struct Buffers {
    packages: Package[>..]&,
    texts: u8[>..]&,
    main_build: u8[>..]&,
}

struct Imports {
    packages: Package[>..]&,
    texts: u8[>..]&,
    main_build: u8[>..]&,
    has_main_build: bool = false,
    harvested: bool = false,
    error: Issue = Issue.None,
    location: discovery::SourceLocation = discovery::SourceLocation {
    },
    system_error: i64 = 0,
    limit: i64 = -1,
}

fn new_imports(buffers: Buffers&) -> Imports {
    assert(buffers.packages.len == 0);
    assert(buffers.texts.len == 0);
    assert(buffers.main_build.len == 0);
    return Imports {
        packages: buffers.packages,
        texts: buffers.texts,
        main_build: buffers.main_build,
        ..
    };
}

fn status(imports: Imports&) -> i32 {
    return if imports.error == Issue.None {
        0
    } else {
        2
    };
}

fn package_name(imports: Imports&, index: i64) -> const u8[:] {
    return text(imports, imports.packages[index].name);
}

fn package_source(imports: Imports&, index: i64) -> const u8[:] {
    return text(imports, imports.packages[index].source);
}

fn main_build_text(imports: Imports&) -> const u8[:] {
    return imports.main_build[0..imports.main_build.len];
}

fn text(imports: Imports&, span: discovery::Span) -> const u8[:] {
    return imports.texts[span.offset..span.offset + span.length];
}

// A missing main.goose is an ordinary library project, not an error.
fn harvest(imports: Imports&, project: u8[:]) {
    assert(!imports.harvested);
    assert(imports.error == Issue.None);
    imports.harvested = true;
    let fd = filesystem::open_project(project);
    if fd < 0 {
        fail(imports, Issue.OpenProject, -fd);
        return;
    }
    harvest_facade(imports, fd);
    if imports.error == Issue.None {
        harvest_sidecar(imports, fd);
    }
    let closed = filesystem::close_project(fd);
    if closed != 0 && imports.error == Issue.None {
        fail(imports, Issue.CloseProject, -closed);
    }
}

fn harvest_facade(imports: Imports&, fd: i32) {
    let kind = filesystem::kind(fd, FACADE);
    if filesystem::missing(kind) != 0 {
        return;
    }
    if kind == filesystem::SYMLINK {
        fail(imports, Issue.FacadeSymlink);
        return;
    }
    if kind != filesystem::FILE {
        fail(imports, Issue.FacadeSpecial);
        return;
    }
    var source: u8[>..] = [];
    let read = filesystem::read(fd, FACADE, source, MAX_FILE_BYTES);
    if read == filesystem::READ_LIMIT {
        fail(imports, Issue.FacadeSize, 0, MAX_FILE_BYTES);
        return;
    }
    if read != 0 {
        fail(imports, Issue.FacadeRead, read);
        return;
    }
    var tokens: discovery::Token[>..] = [];
    let scan = discovery::lex(source, tokens, discovery::SyntaxLimits {
            max_file_bytes: MAX_FILE_BYTES,
            ..
        });
    if scan.issue != discovery::SyntaxIssue.None {
        imports.error = Issue.FacadeLex;
        imports.location = scan.location;
        return;
    }
    scan_declarations(imports, source, tokens);
}

// The sidecar is mirrored verbatim by the runner builder, so it is read here in full.
fn harvest_sidecar(imports: Imports&, fd: i32) {
    let kind = filesystem::kind(fd, SIDECAR);
    if filesystem::missing(kind) != 0 {
        return;
    }
    if kind == filesystem::SYMLINK {
        fail(imports, Issue.SidecarSymlink);
        return;
    }
    if kind != filesystem::FILE {
        fail(imports, Issue.SidecarSpecial);
        return;
    }
    let read = filesystem::read(fd, SIDECAR, imports.main_build, MAX_FILE_BYTES);
    if read == filesystem::READ_LIMIT {
        fail(imports, Issue.SidecarSize, 0, MAX_FILE_BYTES);
        return;
    }
    if read != 0 {
        fail(imports, Issue.SidecarRead, read);
        return;
    }
    imports.has_main_build = true;
}

// Only top-level declarations are read: a bracketed group is skipped whole by its mate, so
// a comment, string, struct body, or function body can never contribute a package.
fn scan_declarations(imports: Imports&, source: u8[:], tokens: discovery::Token[>..]&) {
    var at = 0;
    var statement = true;
    while at < tokens.len && imports.error == Issue.None {
        let token = tokens[at];
        if comment(token) {
            at += 1;
            continue;
        }
        if statement && declaration_start(token, source) {
            at = import_declaration(imports, source, tokens, at);
            statement = true;
            continue;
        }
        if token.mate > at {
            at = token.mate + 1;
            statement = true;
            continue;
        }
        statement = ends_statement(token, source);
        at += 1;
    }
}

fn import_declaration(imports: Imports&, source: u8[:], tokens: discovery::Token[>..]&, at: i64) -> i64 {
    let next = at + 1;
    let name_index = skip_comments(tokens, at + 1);
    if name_index >= tokens.len {
        return next;
    }
    let from_index = skip_comments(tokens, name_index + 1);
    if from_index >= tokens.len || !word(tokens[from_index], source, "from") {
        return next;
    }
    let name_token = tokens[name_index];
    if name_token.kind != discovery::TokenKind.Identifier {
        fail_at(imports, Issue.InvalidDeclaration, name_token.location);
        return tokens.len;
    }
    let name = discovery::token_text(source, name_token);
    if !discovery::import_segment(name) {
        fail_at(imports, Issue.InvalidDeclaration, name_token.location);
        return tokens.len;
    }
    let source_index = skip_comments(tokens, from_index + 1);
    if source_index >= tokens.len || tokens[source_index].kind != discovery::TokenKind.String {
        fail_at(imports, Issue.InvalidDeclaration, name_token.location);
        return tokens.len;
    }
    let end_index = skip_comments(tokens, source_index + 1);
    if end_index >= tokens.len || !symbol(tokens[end_index], source, ";") {
        fail_at(imports, Issue.InvalidDeclaration, name_token.location);
        return tokens.len;
    }
    record_package(imports, name, source, tokens[source_index], name_token.location);
    return end_index + 1;
}

// An identical repeat is the same declaration twice, so it is deduplicated; two different
// sources for one package name are ambiguous and rejected. A repeat decodes into scratch
// storage, so it never consumes owned arena bytes.
fn record_package(imports: Imports&, name: u8[:], source: u8[:], token: discovery::Token,
    location: discovery::SourceLocation) {
    let existing = find_package(imports, name);
    if existing < 0 && imports.packages.len >= MAX_PACKAGES {
        fail_at(imports, Issue.PackageLimit, location, 0, MAX_PACKAGES);
        return;
    }
    var decoded: u8[>..] = [];
    decode_into(decoded, source, token);
    if decoded.len == 0 {
        fail_at(imports, Issue.InvalidDeclaration, location);
        return;
    }
    if existing >= 0 {
        if package_source(imports, existing) != decoded[..] {
            fail_at(imports, Issue.DuplicatePackage, location);
        }
        return;
    }
    let name_span = own_text(imports, name, location);
    if imports.error != Issue.None {
        return;
    }
    let source_span = own_text(imports, decoded[..], location);
    if imports.error != Issue.None {
        return;
    }
    imports.packages.push(Package {
            name: name_span,
            source: source_span
        });
}

fn find_package(imports: Imports&, name: u8[:]) -> i64 {
    for index in 0..imports.packages.len {
        if package_name(imports, index) == name {
            return index;
        }
    }
    return -1;
}

fn own_text(imports: Imports&, value: u8[:], location: discovery::SourceLocation) -> discovery::Span {
    if value.len > MAX_TEXT_BYTES - imports.texts.len {
        fail_at(imports, Issue.TextLimit, location, 0, MAX_TEXT_BYTES);
        return discovery::Span {
        };
    }
    let span = discovery::Span {
        offset: imports.texts.len,
        length: value.len
    };
    imports.texts.append(value);
    return span;
}

// The lexer has already validated every escape, so decoding only maps bytes it accepted.
fn decode_into(out: u8[>..]&, source: u8[:], token: discovery::Token) {
    let inset = if token.raw {
        3
    } else {
        1
    };
    var at = token.span.offset + inset;
    let end = token.span.offset + token.span.length - inset;
    while at < end {
        var byte = source[at];
        if !token.raw && byte == '\\' {
            at += 1;
            if at >= end {
                break;
            }
            byte = source[at];
            if byte == 'n' {
                byte = '\n';
            } else if byte == 'r' {
                byte = '\r';
            } else if byte == 't' {
                byte = '\t';
            } else if byte == '0' {
                byte = 0;
            } else if byte == 'x' && at + 2 < end {
                byte = (hex(source[at + 1]) * 16 + hex(source[at + 2]))as u8;
                at += 2;
            }
        }
        at += 1;
        out.push(byte);
    }
}

fn hex(byte: u8) -> i64 {
    if byte >= '0' && byte <= '9' {
        return byte - '0';
    }
    if byte >= 'a' && byte <= 'f' {
        return (byte - 'a')as i64 + 10;
    }
    return (byte - 'A')as i64 + 10;
}

fn comment(token: discovery::Token) -> bool {
    return token.kind == discovery::TokenKind.LineComment || token.kind == discovery::TokenKind.BlockComment;
}

fn declaration_start(token: discovery::Token, source: u8[:]) -> bool {
    return word(token, source, "import");
}

// Keywords, `from`, and every other spelled word lex as identifiers, never as symbols.
fn word(token: discovery::Token, source: u8[:], expected: const u8[:]) -> bool {
    return token.kind == discovery::TokenKind.Identifier && discovery::token_text(source, token) == expected;
}

fn ends_statement(token: discovery::Token, source: u8[:]) -> bool {
    if token.kind != discovery::TokenKind.Symbol {
        return false;
    }
    let value = discovery::token_text(source, token);
    return value == ";" || value == "}";
}

fn symbol(token: discovery::Token, source: u8[:], expected: const u8[:]) -> bool {
    return token.kind == discovery::TokenKind.Symbol && discovery::token_text(source, token) == expected;
}

fn skip_comments(tokens: discovery::Token[>..]&, start: i64) -> i64 {
    var at = start;
    while at < tokens.len && comment(tokens[at]) {
        at += 1;
    }
    return at;
}

fn fail(imports: Imports&, issue: Issue, system_error: i64 = 0, limit: i64 = -1) {
    fail_at(imports, issue, discovery::SourceLocation {
        }, system_error, limit);
}

fn fail_at(imports: Imports&, issue: Issue, location: discovery::SourceLocation,
    system_error: i64 = 0, limit: i64 = -1) {
    if imports.error != Issue.None {
        return;
    }
    imports.error = issue;
    imports.location = location;
    imports.system_error = system_error;
    imports.limit = limit;
}

fn message(issue: Issue) -> const u8[:] {
    match issue {
        None => {
            return "no error";
        },
        OpenProject => {
            return "cannot open project directory";
        },
        CloseProject => {
            return "cannot close project directory";
        },
        FacadeSymlink => {
            return "main.goose must be a regular file, not a symlink";
        },
        FacadeSpecial => {
            return "main.goose must be a regular file";
        },
        FacadeSize => {
            return "main.goose exceeds the 1 MiB limit";
        },
        FacadeRead => {
            return "cannot read main.goose";
        },
        FacadeLex => {
            return "cannot tokenize main.goose";
        },
        SidecarSymlink => {
            return "main.build must be a regular file, not a symlink";
        },
        SidecarSpecial => {
            return "main.build must be a regular file";
        },
        SidecarSize => {
            return "main.build exceeds the 1 MiB limit";
        },
        SidecarRead => {
            return "cannot read main.build";
        },
        InvalidDeclaration => {
            return "malformed import declaration";
        },
        PackageLimit => {
            return "no more than 64 packages may be declared";
        },
        TextLimit => {
            return "package names and sources exceed 65536 bytes";
        },
        DuplicatePackage => {
            return "a package is declared twice with different sources";
        },
    }
}
