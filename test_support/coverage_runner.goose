// Synthetic provider results for coverage report tests.
namespace coverage_runner_test;

import src.coverage.collector;

fn with_collector<F>(project: const u8[:], output: const u8[:], strict: bool, enabled: bool,
    options: coverage::CollectorConfig = coverage::CollectorConfig {
        ..
    }) {
    var arena: u8[>..] = [];
    var hits: coverage::HitRecord[>..] = [];
    var files: coverage::Span[>..] = [];
    var targets: coverage::TargetRecord[>..] = [];
    var config = options;
    config.project = project;
    config.output = output;
    config.strict = strict;
    config.enabled = enabled;
    var collector = coverage::new_collector(config, arena, hits, files, targets);
    F(collector);
}

fn add_synthetic(collector: coverage::Collector&) {
    let files: const u8[:][1] = ["src/sample.goose"];
    let functions: coverage::FunctionHit[1] = [coverage::FunctionHit {
            qualified_name: "sample::covered",
            file: "src/sample.goose",
            line: 2,
            hits: 3,
        }];
    coverage::add_result(collector, coverage::ProviderResult {
            target: "default",
            profile: "debug",
            compiler: "/usr/bin/clang",
            backend: coverage::Backend.Llvm,
            accuracy: coverage::Accuracy.Exact,
            status: coverage::TargetStatus.Complete,
            files: files,
            functions: functions,
        });
}

fn add_target(collector: coverage::Collector&, target: const u8[:], entry: const u8[:],
    entry_hits: i64, shared_hits: i64) {
    let files: const u8[:][2] = [entry, "src/shared.goose"];
    let functions: coverage::FunctionHit[2] = [coverage::FunctionHit {
            qualified_name: "main",
            file: entry,
            line: 4,
            hits: entry_hits,
        }, coverage::FunctionHit {
            qualified_name: "shared::called",
            file: "src/shared.goose",
            line: 2,
            hits: shared_hits,
        }];
    coverage::add_result(collector, coverage::ProviderResult {
            target: target,
            profile: "debug",
            compiler: "/usr/bin/clang",
            backend: coverage::Backend.Llvm,
            accuracy: coverage::Accuracy.Exact,
            status: coverage::TargetStatus.Complete,
            files: files,
            functions: functions,
        });
}

fn add_partial(collector: coverage::Collector&, target: const u8[:], entry: const u8[:],
    status: coverage::TargetStatus, error: const u8[:]) {
    let files: const u8[:][1] = [entry];
    let functions: coverage::FunctionHit[1] = [coverage::FunctionHit {
            qualified_name: "main",
            file: entry,
            line: 4,
            hits: 1,
        }];
    coverage::add_result(collector, coverage::ProviderResult {
            target: target,
            profile: "debug",
            compiler: "/usr/bin/clang",
            backend: coverage::Backend.Llvm,
            accuracy: coverage::Accuracy.Exact,
            status: status,
            error: error,
            files: files,
            functions: functions,
        });
}
