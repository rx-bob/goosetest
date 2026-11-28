// Install the CLI and the importable runtime package consumers compile against.

import goosetest from "..";

import os;
import std;

import goosetest.src.platform.process;

// The package installs with its relative layout intact, so importing the installed
// goosetest.goose resolves every internal `src.*` import from the installed tree.
let RUNTIME_FILES: const u8[:][10] = [
    "assertions.goose", "assertions_struct.goose", "assertions_values.goose", "context.goose",
    "diagnostics.goose", "diagnostics_values.goose", "execution.goose", "metadata.goose",
    "results.goose", "value_format.goose",
];
let REPORTING_FILES: const u8[:][4] = ["console.goose", "formatting.goose", "ordering.goose", "rows.goose"];

fn main() {
    var prefix: u8[>..] = [];
    if !env("GOOSETEST_INSTALL_PREFIX", prefix) {
        if !env("HOME", prefix) || prefix.len == 0 {
            write_stderr("HOME is unset; set GOOSETEST_INSTALL_PREFIX to an installation directory.\n");
            exit(2);
        }
        prefix.append("/.local");
    }
    if prefix.len == 0 {
        write_stderr("GOOSETEST_INSTALL_PREFIX must not be empty.\n");
        exit(2);
    }
    let bin_directory = str(prefix, "/bin");
    if !directory(bin_directory) {
        write_stderr("Cannot create installation directory.\n");
        exit(2);
    }
    let destination = str(bin_directory, "/goosetest");
    if !installed("build/goosetest", destination, "755") {
        write_stderr("CLI installation failed.\n");
        exit(2);
    }
    let share = str(prefix, "/share/goosetest");
    if !package(share) {
        write_stderr(str("Runtime package installation failed under ", share, ".\n"));
        exit(2);
    }
    write_stdout(str("Installed ", destination, "\nInstalled runtime package in ", share,
        "\nAdd ", bin_directory, " to PATH if needed.\n"));
}

fn package(share: u8[:]) -> bool {
    if !directory(share) || !directory(str(share, "/src")) || !directory(str(share, "/src/runtime"))
        || !directory(str(share, "/src/reporting")) {
        return false;
    }
    if !installed("goosetest.goose", str(share, "/goosetest.goose"), "644") {
        return false;
    }
    for name in RUNTIME_FILES {
        if !installed(str("src/runtime/", name), str(share, "/src/runtime/", name), "644") {
            return false;
        }
    }
    for name in REPORTING_FILES {
        if !installed(str("src/reporting/", name), str(share, "/src/reporting/", name), "644") {
            return false;
        }
    }
    return file_exists(str(share, "/goosetest.goose"));
}

fn directory(path: u8[:]) -> bool {
    return succeeded(process::run(["install", "-d", path], "."));
}

fn installed(source: u8[:], destination: u8[:], mode: u8[:]) -> bool {
    return succeeded(process::run(["install", "-m", mode, source, destination], "."));
}

fn succeeded(result: process::ProcessResult) -> bool {
    return result.outcome == process::Outcome.Exited && result.exit_code == 0 && result.cleanup_error == 0;
}
