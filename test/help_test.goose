// Verify help text documents every supported command and fuzzing option.
namespace help_test;

import goosetest;
import src.help;

fn test_help_documents_commands_and_fuzz_flags(t: goosetest::Test&) {
    let text = help::text();
    t.assert_contains("list", text);
    t.assert_contains("check-mirror", text);
    t.assert_contains("test", text);
    t.assert_contains("fuzz", text);
    t.assert_contains("--fuzz-engine", text);
    t.assert_contains("--fuzz-time-seconds", text);
    t.assert_contains("--fuzz-runs", text);
    t.assert_contains("--fuzz-cc", text);
    t.assert_contains("--fuzz-corpus", text);
    t.assert_contains("--fuzz-artifacts", text);
    t.assert_contains("--no-sanitizers", text);
}
