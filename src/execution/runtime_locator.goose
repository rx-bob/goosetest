// Zero-config runtime package resolution in one strict, documented order.
namespace runtime_locator;

import src.platform.filesystem;

let MAX_PATH = 4095;
let FACADE_FILE: const u8[:] = "goosetest.goose";
let EXECUTION_DIRECTORY: const u8[:] = "src/runtime";
let EXECUTION_FILE: const u8[:] = "execution.goose";
let BUNDLED_SUFFIX: const u8[:] = "/../share/goosetest";

// A declared package and GOOSETEST_RUNTIME are pinned: an unusable pin fails instead of
// silently resolving another installation, because a version override must never be
// ignored. The bundled sibling and the development checkout are a search, and every
// candidate must expose the facade as a regular file.
struct Request {
    declared: const u8[:] = "",
    project: const u8[:] = "",
    executable: const u8[:] = "",
    environment: const u8[:] = "",
    workdir: const u8[:] = "",
}

// Both output builders start empty; the caller owns their storage and reads them on failure.
fn resolve(request: Request, directory: u8[>..]&, diagnostic: u8[>..]&) -> bool {
    assert(directory.len == 0);
    assert(diagnostic.len == 0);
    if request.declared.len > 0 {
        return pinned(request, request.declared, "declared goosetest package", directory, diagnostic);
    }
    if request.environment.len > 0 {
        return pinned(request, request.environment, "GOOSETEST_RUNTIME", directory, diagnostic);
    }
    return search(request, directory, diagnostic);
}

fn pinned(request: Request, value: u8[:], label: const u8[:], directory: u8[>..]&,
    diagnostic: u8[>..]&) -> bool {
    var candidate: u8[>..] = [];
    if !candidate_path(candidate, value, request.project) {
        diagnostic.append(str("cannot use ", label, ": the path is empty or longer than 4095 bytes\n"));
        hint(diagnostic);
        return false;
    }
    if !package_directory(candidate) {
        diagnostic.append(str("cannot use ", label, ": ", candidate, " has no ", FACADE_FILE,
            " regular file\n"));
        hint(diagnostic);
        return false;
    }
    directory.append(candidate);
    return true;
}

fn search(request: Request, directory: u8[>..]&, diagnostic: u8[>..]&) -> bool {
    var executable: u8[>..] = [];
    var native_error: i64 = 0;
    if request.executable.len > 0 {
        executable.append(request.executable);
    } else {
        native_error = filesystem::executable_path(executable);
    }
    let known = executable.len > 0 && executable.len <= MAX_PATH;
    if known {
        let root = directory_of(executable);
        if bundled(root, directory) || checkout(root, directory) {
            return true;
        }
    }
    if request.workdir.len > 0 {
        // Relative and ./ spellings are embedded in the generated import, so resolve them
        // against the real working directory; absolute spellings stay as the user wrote them.
        if request.workdir[0] == '/' {
            if checkout(request.workdir, directory) {
                return true;
            }
        } else {
            var workdir: u8[>..] = [];
            if filesystem::canonical(request.workdir, workdir) == 0
                && checkout(workdir[..], directory) {
                return true;
            }
        }
    }
    report(request, known, executable, native_error, diagnostic);
    return false;
}

// Step three: the package installed beside the executable under <prefix>/share/goosetest.
fn bundled(root: u8[:], directory: u8[>..]&) -> bool {
    var candidate: u8[>..] = [];
    if !join_path(candidate, root, BUNDLED_SUFFIX) {
        return false;
    }
    if !package_directory(candidate) {
        return false;
    }
    directory.append(candidate);
    return true;
}

// Step four: the nearest ancestor holding a development checkout, nearest directory first.
fn checkout(start: u8[:], directory: u8[>..]&) -> bool {
    var candidate = trim_slashes(start);
    while candidate.len > 0 && candidate.len <= MAX_PATH {
        if checkout_directory(candidate) {
            directory.append(candidate);
            return true;
        }
        let parent = parent_directory(candidate);
        if parent.len >= candidate.len {
            return false;
        }
        candidate = parent;
    }
    return false;
}

// A checkout also carries the execution layer, so a stray goosetest.goose never matches.
fn checkout_directory(path: u8[:]) -> bool {
    if !package_directory(path) {
        return false;
    }
    var execution: u8[>..] = [];
    if !join_path(execution, path, EXECUTION_DIRECTORY) {
        return false;
    }
    return regular_file(execution, EXECUTION_FILE);
}

fn package_directory(directory: u8[:]) -> bool {
    return regular_file(directory, FACADE_FILE);
}

// Directory opens never follow links, matching the read-only filesystem boundary.
fn regular_file(directory: u8[:], name: const u8[:]) -> bool {
    if directory.len == 0 || directory.len > MAX_PATH || name.len == 0 || name.len > 255 {
        return false;
    }
    let fd = filesystem::open_project(directory);
    if fd < 0 {
        return false;
    }
    let found = filesystem::kind(fd, name) == filesystem::FILE;
    let closed = filesystem::close_project(fd);
    return found && closed == 0;
}

fn report(request: Request, known: bool, executable: u8[:], native_error: i64,
    diagnostic: u8[>..]&) {
    diagnostic.append("cannot locate the goosetest runtime package; checked:\n");
    if known {
        let root = directory_of(executable);
        var bundled_path: u8[>..] = [];
        if join_path(bundled_path, root, BUNDLED_SUFFIX) {
            diagnostic.append(str("  bundled: ", bundled_path, "\n"));
        }
        diagnostic.append(str("  checkout: ", root, " and its parents\n"));
    } else if request.executable.len > 0 {
        diagnostic.append(str("  executable: ", request.executable, " is longer than 4095 bytes\n"));
    } else {
        diagnostic.append(str("  executable: unavailable (native error ", native_error, ")\n"));
    }
    if request.workdir.len > 0 {
        diagnostic.append(str("  workdir: ", request.workdir, " and its parents\n"));
    }
    diagnostic.append(str("each candidate needs a ", FACADE_FILE, " regular file; a checkout also needs ",
        EXECUTION_DIRECTORY, "/", EXECUTION_FILE, "\n"));
    hint(diagnostic);
}

fn hint(diagnostic: u8[>..]&) {
    diagnostic.append("Set GOOSETEST_RUNTIME to the goosetest package directory, or declare ");
    diagnostic.append("`import goosetest from \"<path>\";` in main.goose.\n");
}

// Relative pins resolve against the project root; absolute pins are taken as given.
fn candidate_path(out: u8[>..]&, value: u8[:], project: u8[:]) -> bool {
    let trimmed = trim_slashes(value);
    if trimmed.len == 0 || trimmed.len > MAX_PATH {
        return false;
    }
    if trimmed[0] == '/' || project.len == 0 {
        out.append(trimmed);
        return true;
    }
    return join_path(out, project, trimmed);
}

fn join_path(out: u8[>..]&, left: u8[:], right: u8[:]) -> bool {
    if left.len == 0 || right.len == 0 {
        return false;
    }
    let separator = if left[left.len - 1] == '/' || right[0] == '/' {
        0
    } else {
        1
    };
    if left.len + right.len + separator > MAX_PATH {
        return false;
    }
    out.append(left);
    if separator == 1 {
        out.push('/');
    }
    out.append(right);
    return true;
}

fn trim_slashes(value: u8[:]) -> u8[:] {
    var length = value.len;
    while length > 1 && value[length - 1] == '/' {
        length -= 1;
    }
    return value[0..length];
}

// "/a/b" keeps "/a"; "/a" keeps "/"; "a" has no directory and yields an empty slice.
fn directory_of(path: u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    let cut = parent_cut(path);
    if cut > 0 {
        out.append(path[0..cut]);
    }
    return out;
}

fn parent_directory(path: u8[:]) -> u8[:] {
    return path[0..parent_cut(path)];
}

fn parent_cut(path: u8[:]) -> i64 {
    var cut = path.len;
    while cut > 0 && path[cut - 1] != '/' {
        cut -= 1;
    }
    if cut > 1 {
        cut -= 1;
    }
    return cut;
}
