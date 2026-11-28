// Structural cost boundary for default-on coverage: one report publication per run.
namespace coverage;

import src.coverage.collector;
import src.platform.coverage_io;

// The final report is serialized and published once, after the target loop. The collector
// records the successful publication, and finish stores the completion it returned, so a
// repeated finish returns that real first result instead of writing a second document.
fn publish_report(collector: Collector&, bytes: const u8[:]) -> bool {
    let written = coverage_io::write(collector.config.project, collector.config.output, bytes[..]) == 0;
    collector.published = written;
    return written;
}
