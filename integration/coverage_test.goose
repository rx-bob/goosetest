// Coverage reports are checked by the independent Ruby verifier, not by the CLI itself.
namespace coverage_integration_test;

import goosetest;
import src.platform.process;

fn test_independent_coverage_verifier(outer: goosetest::Test&) {
    var cli: u8[>..] = [];
    if !env("GOOSETEST_CLI", cli) || cli.len == 0 {
        cli.append("build/goosetest");
    }
    var cwd: u8[..4096] = [];
    cwd.append(".");
    const argv: const u8[:][3] = ["ruby", "integration/fixtures/coverage/verify.rb", cli[..]];
    let result = process::run(argv[..], cwd, process::Limits {
            deadline_ms: 600000,
            grace_ms: 1000
        });
    outer.assert_eq(process::Outcome.Exited, result.outcome);
    outer.assert_eq(0, result.exit_code);
}
