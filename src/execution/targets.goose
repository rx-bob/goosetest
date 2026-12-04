// Target result precedence and continuation policy are independent of CLI output.
namespace targets;

import os;
import std;

import src.arguments;
import src.config.model;
import src.discovery.paths;
import src.execution.command;

enum State {
    NotRun,
    SelectionExcluded,
    DisabledOnly,
    Passed,
    AssertionFailure,
    Incomplete,
    Cancelled,
}

struct Result {
    state: State = State.NotRun,
    status: i32 = 0,
    continue_allowed: bool = true,
}

fn not_run() -> Result {
    return Result {
    };
}

fn selection_excluded() -> Result {
    return Result {
        state: State.SelectionExcluded,
        ..
    };
}

fn initialize_results(results: Result[>..]&, match_counts: i64[:]) {
    for count in match_counts {
        if count == 0 {
            results.push(selection_excluded());
        } else {
            results.push(not_run());
        }
    }
}

fn from_execution(status: i32, executable_cases: i64, continue_allowed: bool) -> Result {
    if status >= 128 {
        return Result {
            state: State.Cancelled,
            status: status,
            continue_allowed: false,
        };
    }
    if status == 2 {
        return Result {
            state: State.Incomplete,
            status: status,
            continue_allowed: continue_allowed,
        };
    }
    if status == 1 {
        return Result {
            state: State.AssertionFailure,
            status: status,
            continue_allowed: continue_allowed,
        };
    }
    if executable_cases == 0 {
        return Result {
            state: State.DisabledOnly,
            ..
        };
    }
    return Result {
        state: State.Passed,
        ..
    };
}

fn should_continue(result: Result, fail_fast: bool) -> bool {
    if result.state == State.Cancelled || (result.status == 2 && !result.continue_allowed) {
        return false;
    }
    return !fail_fast || result.status == 0;
}

fn aggregate(results: Result[:]) -> i32 {
    for result in results {
        if result.state == State.Cancelled {
            return result.status;
        }
    }
    for result in results {
        if result.status == 2 {
            return 2;
        }
    }
    for result in results {
        if result.status == 1 {
            return 1;
        }
    }
    return 0;
}

fn resolve_targets(options: arguments::Options&, configuration: config::Configuration&, selected: i64[>..]&) -> bool {
    if !configuration.configured {
        if options.target_count > 0 {
            if options.targets != "default\0" {
                write_stderr("ERROR: target is not configured: default\n");
                return false;
            }
        }
        selected.push(-1);
        return true;
    }
    if options.target_count == 0 && !options.target_all {
        for index in 0..configuration.targets.len {
            selected.push(index);
        }
    } else if options.target_all {
        for index in 0..configuration.targets.len {
            selected.push(index);
        }
    } else {
        var start: i64 = 0;
        while start < options.targets.len {
            var end = start;
            while end < options.targets.len && options.targets[end] != 0 {
                end += 1;
            }
            let name = options.targets[start..end];
            var found: i64 = -1;
            for index in 0..configuration.targets.len {
                let target = configuration.targets[index];
                if config::text_value(configuration, target.name) == name {
                    found = index;
                    break;
                }
            }
            if found < 0 {
                write_stderr(str("ERROR: unknown target: ", name, "\n"));
                return false;
            }
            selected.push(found);
            start = end + 1;
        }
    }
    sort(selected) {
        a,
        b => discovery::bytewise_less(
            config::text_value(configuration, configuration.targets[a].name),
            config::text_value(configuration, configuration.targets[b].name)
        )
    };
    return true;
}

// Configured and zero-root targets share one deterministic ephemeral root; the target's
// workspace path and configured build sidecar are carried in command::Target.
fn selected_target(configuration: config::Configuration&, target_index: i64,
    workspace: const u8[:]) -> command::Target {
    if target_index < 0 {
        return command::Target {
            name: "",
            build: "",
            workspace: workspace,
        };
    }
    let target = configuration.targets[target_index];
    return command::Target {
        name: config::text_value(configuration, target.name),
        build: config::target_build(configuration, target),
        workspace: workspace,
    };
}
