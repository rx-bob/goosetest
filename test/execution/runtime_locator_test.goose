// Runtime package resolution precedence, diagnostics, and the installed package layout.
namespace runtime_locator_test;

import os;
import std;

import goosetest;
import src.execution.runtime_locator;
import src.platform.filesystem;
import src.platform.process;
import test_support.filesystem;
import test_support.selfhost;

let CONSUMER_BODY: const u8[:] = """
import os;
import std;

fn main() {
    var cases: goosetest::CaseResult[>..] = [];
    var failures: goosetest::Failure[>..] = [];
    var diagnostics: u8[>..] = [];
    var metadata: u8[>..] = [];
    var results = goosetest::new_results(cases, failures, diagnostics, metadata, goosetest::Limits {
        ..
    });
    var t = goosetest::Test {
        results: results,
        ..
    };
    goosetest::execute_case(t) {
        t.assert_true(true);
        t.assert_eq(2, 2);
    }
    write_stdout(str("cases ", t.results.cases.len, "\n"));
}
""";

fn make_package(parent: u8[:], name: u8[:]) -> u8[>..] {
    let root = str(parent, "/", name);
    assert(make_dir(root));
    assert(make_dir(str(root, "/src")));
    assert(make_dir(str(root, "/src/runtime")));
    assert(write_file(str(root, "/goosetest.goose"), "// facade\n"));
    assert(write_file(str(root, "/src/runtime/execution.goose"), "// execution\n"));
    return root;
}

fn resolve_directory(request: runtime_locator::Request) -> u8[>..] {
    var directory: u8[>..] = [];
    var diagnostic: u8[>..] = [];
    let found = runtime_locator::resolve(request, directory, diagnostic);
    if !found {
        write_stderr(diagnostic);
    }
    assert(found);
    assert(diagnostic.len == 0);
    return directory;
}

fn rejected(request: runtime_locator::Request) -> u8[>..] {
    var directory: u8[>..] = [];
    var diagnostic: u8[>..] = [];
    assert(!runtime_locator::resolve(request, directory, diagnostic));
    assert(directory.len == 0);
    assert(diagnostic.len > 0);
    return diagnostic;
}

fn test_precedence(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let declared = make_package(scratch, "declared");
    let environment = make_package(scratch, "environment");
    let checkout = make_package(scratch, "checkout");
    assert(make_dir(str(checkout, "/build")));
    let prefix = str(scratch, "/prefix");
    assert(make_dir(prefix));
    assert(make_dir(str(prefix, "/bin")));
    assert(make_dir(str(prefix, "/share")));
    assert(make_package(str(prefix, "/share"), "goosetest") == str(prefix, "/share/goosetest"));
    let exe = str(checkout, "/build/goosetest");
    // One request per step: declaration, override, bundled sibling, then the checkout ancestor.
    assert(resolve_directory(runtime_locator::Request {
            declared: declared,
            project: scratch,
            executable: exe,
            environment: environment,
            ..
        }) == declared);
    assert(resolve_directory(runtime_locator::Request {
            executable: exe,
            environment: environment,
            ..
        }) == environment);
    assert(resolve_directory(runtime_locator::Request {
            executable: str(prefix, "/bin/goosetest"),
            ..
        }) == str(prefix, "/bin/../share/goosetest"));
    assert(resolve_directory(runtime_locator::Request {
            executable: exe,
            ..
        }) == checkout);
}

// A declared source may be absolute, relative to the project, or spelled through `..` the way
// an example project pins the checkout it lives in. Trailing slashes never reach the caller.
fn test_declared_forms(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let package = make_package(scratch, "runtime");
    assert(resolve_directory(runtime_locator::Request {
            declared: str(package, "/"),
            ..
        }) == package);
    assert(resolve_directory(runtime_locator::Request {
            declared: "runtime",
            project: scratch,
            ..
        }) == package);
    assert(resolve_directory(runtime_locator::Request {
            declared: "runtime/../runtime",
            project: scratch,
            ..
        }) == str(scratch, "/runtime/../runtime"));
    var long: u8[>..] = [];
    long.push('/');
    for index in 0..4096 {
        long.push('x');
    }
    let diagnostic = rejected(runtime_locator::Request {
            declared: long,
            ..
        });
    assert(find(diagnostic, "4095") >= 0);
}

// A pin never falls back: a stale declaration or override fails instead of silently running a
// different installation, while an empty value means the step is unset.
fn test_pinned_failures(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let checkout = make_package(scratch, "checkout");
    let missing = str(scratch, "/missing");
    let declared = rejected(runtime_locator::Request {
            declared: missing,
            executable: str(checkout, "/goosetest"),
            ..
        });
    assert(find(declared, "declared goosetest package") >= 0);
    assert(find(declared, missing) >= 0);
    assert(find(declared, "GOOSETEST_RUNTIME") >= 0);
    let environment = rejected(runtime_locator::Request {
            executable: str(checkout, "/goosetest"),
            environment: missing,
            ..
        });
    assert(find(environment, "GOOSETEST_RUNTIME") >= 0);
    assert(find(environment, missing) >= 0);
    assert(resolve_directory(runtime_locator::Request {
            declared: "",
            executable: str(checkout, "/goosetest"),
            environment: "",
            ..
        }) == checkout);
}

// Neither the bundled sibling nor a checkout candidate counts without the module files, and a
// linked package directory is refused rather than followed.
fn test_candidate_validation(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let prefix = str(scratch, "/prefix");
    assert(make_dir(prefix));
    assert(make_dir(str(prefix, "/bin")));
    assert(make_dir(str(prefix, "/share")));
    let bundled = str(prefix, "/share/goosetest");
    assert(make_dir(bundled));
    assert(make_dir(str(bundled, "/src")));
    assert(make_dir(str(bundled, "/src/runtime")));
    assert(write_file(str(bundled, "/src/runtime/execution.goose"), "// execution\n"));
    let candidate = str(prefix, "/bin/../share/goosetest");
    let checkout = make_package(scratch, "checkout");
    // A bundled directory without the facade leaves the search running.
    assert(resolve_directory(runtime_locator::Request {
            executable: str(prefix, "/bin/goosetest"),
            workdir: checkout,
            ..
        }) == checkout);
    // A facade without the execution layer is not a development checkout.
    let partial = str(scratch, "/partial");
    assert(make_dir(partial));
    assert(write_file(str(partial, "/goosetest.goose"), "// facade\n"));
    let diagnostic = rejected(runtime_locator::Request {
            executable: str(prefix, "/bin/goosetest"),
            workdir: partial,
            ..
        });
    assert(find(diagnostic, candidate) >= 0);
    // Once the bundled package is complete it wins over the working directory.
    assert(write_file(str(bundled, "/goosetest.goose"), "// facade\n"));
    assert(resolve_directory(runtime_locator::Request {
            executable: str(prefix, "/bin/goosetest"),
            workdir: partial,
            ..
        }) == candidate);
    // A linked package directory is never followed, even when it is complete.
    let linked = str(scratch, "/linked");
    assert(make_dir(linked));
    assert(make_dir(str(linked, "/bin")));
    assert(make_dir(str(linked, "/share")));
    assert(filesystem_support::symlink(bundled, str(linked, "/share/goosetest")) == 0);
    let linked_diagnostic = rejected(runtime_locator::Request {
            executable: str(linked, "/bin/goosetest"),
            workdir: partial,
            ..
        });
    assert(find(linked_diagnostic, str(linked, "/bin/../share/goosetest")) >= 0);
}

// The walk starts at the executable's own directory and stops at the nearest usable checkout.
fn test_relative_workdir(outer: goosetest::Test&) {
    // The test process runs at the repository root, so "." and a project-relative spelling
    // must both resolve to the same absolute checkout that owns goosetest.goose.
    let root = resolve_directory(runtime_locator::Request {
            executable: "/bin/true",
            workdir: ".",
        });
    assert(root.len > 1);
    assert(root[0] == '/');
    var facade: u8[>..] = [];
    assert(read_file(str(root, "/goosetest.goose"), facade));
    let project = resolve_directory(runtime_locator::Request {
            executable: "/bin/true",
            workdir: "examples/basic",
        });
    assert(project == root);
}

fn test_checkout_search(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let tree = str(scratch, "/tree");
    assert(make_dir(tree));
    assert(write_file(str(tree, "/goosetest.goose"), "// facade\n"));
    assert(make_dir(str(tree, "/src")));
    assert(make_dir(str(tree, "/src/runtime")));
    assert(write_file(str(tree, "/src/runtime/execution.goose"), "// execution\n"));
    let inner = make_package(tree, "inner");
    assert(make_dir(str(inner, "/deep")));
    assert(resolve_directory(runtime_locator::Request {
            executable: str(inner, "/deep/bin/goosetest"),
            ..
        }) == inner);
    assert(resolve_directory(runtime_locator::Request {
            executable: str(tree, "/build/goosetest"),
            ..
        }) == tree);
    // The working directory is the fallback when the executable sits outside any checkout.
    assert(resolve_directory(runtime_locator::Request {
            executable: str(scratch, "/outside/bin/goosetest"),
            workdir: inner,
            ..
        }) == inner);
}

fn test_missing_diagnostic(outer: goosetest::Test&) {
    let scratch = selfhost::scratch(outer);
    let diagnostic = rejected(runtime_locator::Request {
            executable: str(scratch, "/bin/goosetest"),
            workdir: scratch,
            ..
        });
    assert(find(diagnostic, "cannot locate the goosetest runtime package") >= 0);
    assert(find(diagnostic, str(scratch, "/bin/../share/goosetest")) >= 0);
    assert(find(diagnostic, "checkout:") >= 0);
    assert(find(diagnostic, "goosetest.goose") >= 0);
    assert(find(diagnostic, "GOOSETEST_RUNTIME") >= 0);
}

fn test_executable_path(outer: goosetest::Test&) {
    var path: u8[>..] = [];
    assert(filesystem::executable_path(path) == 0);
    assert(path.len > 1);
    assert(path[0] == '/');
    assert(path[path.len - 1] != '/');
    assert(file_exists(path));
    // An empty request reads that native path: the search then finds a checkout above this
    // binary (the generated tree inside the repository) or falls back to the working directory.
    let scratch = selfhost::scratch(outer);
    let checkout = make_package(scratch, "checkout");
    var directory: u8[>..] = [];
    var diagnostic: u8[>..] = [];
    let found = runtime_locator::resolve(runtime_locator::Request {
            workdir: checkout,
            ..
        }, directory, diagnostic);
    assert(found);
    assert(file_exists(str(directory, "/goosetest.goose")));
}

// The install script runs from a source root shaped like this repository, so the real package
// modules are installed into a fresh prefix and then compiled as an imported package.
fn test_packaged_install(outer: goosetest::Test&) {
    let checkout = checkout_root();
    let scratch = selfhost::scratch(outer);
    let sandbox = str(scratch, "/checkout");
    assert(prepare_checkout(checkout, sandbox));
    let prefix = str(scratch, "/prefix");
    let share = str(prefix, "/share/goosetest");
    assert(install_package(scratch, sandbox, checkout));
    assert(file_exists(str(prefix, "/bin/goosetest")));
    var expected: u8[>..] = [];
    var actual: u8[>..] = [];
    assert(read_file(str(checkout, "/goosetest.goose"), expected));
    assert(read_file(str(share, "/goosetest.goose"), actual));
    assert(expected == actual);
    assert(same_modules(str(checkout, "/src/runtime"), str(share, "/src/runtime")));
    assert(same_modules(str(checkout, "/src/reporting"), str(share, "/src/reporting")));
    let consumer = str(scratch, "/consumer");
    assert(make_dir(consumer));
    assert(write_consumer(consumer, share));
    assert(run_consumer(consumer, str(scratch, "/goose_home")));
}

// The sandbox mirrors the repository layout the installer copies from, plus a stand-in CLI.
fn prepare_checkout(checkout: u8[:], sandbox: u8[:]) -> bool {
    if !make_dir(sandbox) || !make_dir(str(sandbox, "/build")) || !make_dir(str(sandbox, "/src")) {
        return false;
    }
    if !make_dir(str(sandbox, "/src/runtime")) || !make_dir(str(sandbox, "/src/reporting")) {
        return false;
    }
    if !copy_file(str(checkout, "/goosetest.goose"), str(sandbox, "/goosetest.goose")) {
        return false;
    }
    if !copy_modules(str(checkout, "/src/runtime"), str(sandbox, "/src/runtime")) {
        return false;
    }
    if !copy_modules(str(checkout, "/src/reporting"), str(sandbox, "/src/reporting")) {
        return false;
    }
    return write_file(str(sandbox, "/build/goosetest"), "#!/bin/sh\nexit 0\n");
}

fn install_package(scratch: u8[:], sandbox: u8[:], checkout: u8[:]) -> bool {
    let installer = str(scratch, "/install");
    let goose_home = str(scratch, "/goose_home");
    let script = str(checkout, "/scripts/install.goose");
    let build_argv: const u8[:][7] = [
        "goose", "build", "--debug", "--offline", script, "-o", installer,
    ];
    let built = process::run_extended(build_argv, checkout, goose_home, no_environment(),
        str(scratch, "/build.log"), limits());
    if !succeeded(built) {
        return false;
    }
    let entry = str("GOOSETEST_INSTALL_PREFIX=", str(scratch, "/prefix"));
    let environment: const u8[:][1] = [entry];
    let install_argv: const u8[:][1] = [installer];
    let install_log = str(sandbox, "/install.log");
    let installed = process::run_extended(install_argv, sandbox, "", environment, install_log,
        limits());
    return succeeded(installed) && find(log_text(install_log), "/share/goosetest") >= 0;
}

fn write_consumer(consumer: u8[:], share: u8[:]) -> bool {
    var source: u8[>..] = [];
    source.append("import goosetest from \"");
    source.append(share);
    source.append("\";\n");
    source.append(CONSUMER_BODY);
    return write_file(str(consumer, "/main.goose"), source);
}

// A consumer that only names the installed package proves it is usable as an import.
fn run_consumer(consumer: u8[:], goose_home: u8[:]) -> bool {
    let source = str(consumer, "/main.goose");
    let binary = str(consumer, "/consumer");
    let build_argv: const u8[:][7] = [
        "goose", "build", "--debug", "--offline", source, "-o", binary,
    ];
    let compiled = process::run_extended(build_argv, consumer, goose_home, no_environment(),
        str(consumer, "/build.log"), limits());
    if !succeeded(compiled) {
        return false;
    }
    let output = str(consumer, "/consumer.stdout");
    let run_argv: const u8[:][1] = [binary];
    if !succeeded(process::run_to_file(run_argv, consumer, output, limits())) {
        return false;
    }
    return find(log_text(output), "cases 1") >= 0;
}

fn log_text(path: u8[:]) -> u8[>..] {
    var text: u8[>..] = [];
    assert(read_file(path, text));
    return text;
}

fn no_environment() -> const u8[:][0] {
    return [];
}

fn limits() -> process::Limits {
    return process::Limits {
        deadline_ms: 300000,
        grace_ms: 1000
    };
}

// The install check needs this repository as its source root, which the self-host project is.
fn checkout_root() -> u8[>..] {
    var directory: u8[>..] = [];
    var diagnostic: u8[>..] = [];
    let found = runtime_locator::resolve(runtime_locator::Request {
            workdir: ".",
            ..
        }, directory, diagnostic);
    if !found {
        write_stderr(diagnostic);
    }
    assert(found);
    return directory;
}

fn succeeded(result: process::ProcessResult) -> bool {
    return result.outcome == process::Outcome.Exited && result.exit_code == 0
        && result.cleanup_error == 0;
}

fn copy_file(source: u8[:], destination: u8[:]) -> bool {
    var bytes: u8[>..] = [];
    if !read_file(source, bytes) {
        return false;
    }
    return write_file(destination, bytes);
}

fn copy_modules(source: u8[:], destination: u8[:]) -> bool {
    var listing: u8[>..] = [];
    if !list_dir(source, listing) {
        return false;
    }
    let names = split(listing[..], '\n');
    var copied = false;
    for name in names {
        if name.len == 0 || !ends_with(name, ".goose") {
            continue;
        }
        if !copy_file(str(source, "/", name), str(destination, "/", name)) {
            return false;
        }
        copied = true;
    }
    return copied;
}

// Every module of the source tree is installed byte for byte; a missing module fails the check.
fn same_modules(source: u8[:], destination: u8[:]) -> bool {
    var listing: u8[>..] = [];
    if !list_dir(source, listing) {
        return false;
    }
    let names = split(listing[..], '\n');
    var checked = 0;
    for name in names {
        if name.len == 0 || !ends_with(name, ".goose") {
            continue;
        }
        var expected: u8[>..] = [];
        var actual: u8[>..] = [];
        if !read_file(str(source, "/", name), expected) {
            return false;
        }
        if !read_file(str(destination, "/", name), actual) {
            return false;
        }
        if expected != actual {
            return false;
        }
        checked += 1;
    }
    return checked > 0;
}
