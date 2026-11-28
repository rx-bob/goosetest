// Publish the single deterministic runner source before the compiler reads it.
namespace artifacts;

import src.generation.model;
import src.platform.staging;

fn publish(fd: i32, output: generation::Output&, target_name: u8[:] = "") -> i32 {
    if generation::status(output) != 0 {
        return -1;
    }
    let runner_path: u8[>..] = if target_name.len == 0 {
        "runner.goose"
    } else {
        str(target_name, "/runner.goose")
    };
    var names: u8[>..] = [];
    names.append(runner_path);
    names.push('\n');
    let prepared = staging::prepare(fd, names);
    if prepared != 0 {
        return prepared;
    }
    let written = staging::write(fd, runner_path, output.source[..]);
    if written != 0 {
        return written;
    }
    return staging::finish(fd, names);
}
