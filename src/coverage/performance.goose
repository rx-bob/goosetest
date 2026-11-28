// Structural cost boundary for default-on coverage: one report publication per run.
namespace coverage;

import src.coverage.collector;
import src.platform.coverage_io;

// The final report is serialized and published once, after the target loop. The collector
// records the publication attempt before the atomic write, so a repeated finish cannot
// replace the current run's document or mix a partial run with a later one.
fn publish_report(collector: Collector&, bytes: const u8[:]) -> bool {
    collector.published = true;
    return coverage_io::write(collector.config.project, collector.config.output, bytes[..]) == 0;
}
