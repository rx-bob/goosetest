# frozen_string_literal: true

# Provider selection honors spaced compiler paths, probes once, and warns once per run.
require_relative '../../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
goose = FixtureSupport.which('goose')
repo = FixtureSupport.repo
FixtureSupport.assert(!goose.nil?, 'goose is required')

Dir.mktmpdir('goosetest-coverage-provider-') do |temporary|
  root = Pathname.new(temporary).realpath
  project = root / 'provider project'
  (project / 'tests/alpha').mkdir(parents: true)
  (project / 'tests/beta').mkdir
  targets = %w[alpha beta].map do |name|
    { 'name' => name, 'entry' => "goosetest_#{name}.goose",
      'tests' => [{ 'path' => "tests/#{name}", 'kind' => 'unit' }] }
  end
  (project / 'goosetest.json').write_text(FixtureSupport.json_dump(
                                            { 'version' => 1, 'targets' => targets }
                                          ))
  %w[alpha beta].each do |name|
    (project / "goosetest_#{name}.goose").write_text(
      "import goosetest from \"#{repo}\";\n" \
      "import goosetest_generated.#{name}.runner;\n" \
      'fn main() { exit(goosetest_generated::run_all()); }' + "\n"
    )
    (project / "tests/#{name}/case_test.goose").write_text(
      "namespace #{name}_test;\nimport goosetest;\n" \
      'fn test_ok(t: goosetest::Test&) { t.assert_true(true); }' + "\n"
    )
  end

  work = root / 'work'
  (work / 'tool dir').mkdir(parents: true)
  vendor = work / 'tool dir' / 'vendor cc'
  vendor.write_text(<<~'SH')
    #!/bin/sh
    if [ "$1" = "--version" ]; then
      printf 'vendor --version\n' >> "$GT_PROBE_LOG"
      printf 'Vendor C 1.0\n'
      exit 0
    fi
    printf 'vendor %s\n' "$*" >> "$GT_PROBE_LOG"
    exit 0
  SH
  vendor.chmod(0o755)
  driver = work / 'compiler driver'
  driver.write_text(<<~'SH')
    #!/bin/sh
    printf 'driver %s\n' "$*" >> "$GT_PROBE_LOG"
    if [ "$1" = "toolchain" ]; then
      printf 'C compiler:   Vendor C 1.0, found --compiler\n              %s\n' "$GT_VENDOR"
      exit 0
    fi
    exec "$GT_GOOSE" "$@"
  SH
  driver.chmod(0o755)

  probe_log = root / 'probes.txt'
  probe_log.write_text('')
  env = FixtureSupport.environment(
    'GOOSE_HOME' => (root / 'cache').to_s,
    'GT_PROBE_LOG' => probe_log.to_s,
    'GT_GOOSE' => goose.to_s,
    'GT_VENDOR' => vendor.to_s
  )
  arguments = [cli, 'test', '--project', project, '--target', 'alpha', '--target', 'beta',
               '--compiler', driver]
  run = FixtureSupport.run_capture(arguments, chdir: work, env: env, timeout: 300)
  FixtureSupport.assert_equal(0, run.status, 'unsupported non-strict status')
  warnings = run.stderr.lines.count { |line| line.include?('unsupported C compiler') }
  FixtureSupport.assert_equal(1, warnings, 'selection warning count')
  probes = probe_log.read_text.lines
  FixtureSupport.assert_equal(1, probes.count { |line| line.start_with?('driver toolchain') },
                              'toolchain probe count across two targets')
  FixtureSupport.assert_equal(1, probes.count { |line| line.start_with?('vendor --version') },
                              'version probe count across two targets')

  report = FixtureSupport.json_load(project / 'coverage/goose.json')
  FixtureSupport.assert_equal(true, report['incomplete'], 'unsupported run marked complete')
  FixtureSupport.assert_equal(%w[alpha beta],
                              report['targets'].map { |target| target['name'] }.sort,
                              'target records')
  report['targets'].each do |target|
    FixtureSupport.assert_equal('unknown', target['backend'], "#{target['name']} backend")
    FixtureSupport.assert_equal('failed', target['status'], "#{target['name']} status")
    FixtureSupport.assert_equal('unsupported C compiler', target['error'], 'target error')
    FixtureSupport.assert_equal(vendor.to_s, target['compiler'], 'spaced compiler path')
  end

  probe_log.write_text('')
  strict = FixtureSupport.run_capture(arguments + ['--coverage-strict'],
                                      chdir: work, env: env, timeout: 300)
  FixtureSupport.assert_equal(2, strict.status, 'unsupported strict status')
  FixtureSupport.assert_equal(1, strict.stderr.lines.count { |line|
    line.include?('unsupported C compiler')
  }, 'strict selection warning count')

  probe_log.write_text('')
  disabled = FixtureSupport.run_capture(arguments + ['--no-coverage'],
                                        chdir: work, env: env, timeout: 300)
  FixtureSupport.assert_equal(0, disabled.status, '--no-coverage status')
  FixtureSupport.assert(!disabled.stderr.include?('WARNING: coverage'.b),
                        'disabled run warned about coverage')
  probes = probe_log.read_text
  FixtureSupport.assert(!probes.include?('toolchain'), 'disabled run probed the toolchain')
  FixtureSupport.assert(!probes.include?('vendor'), 'disabled run probed the compiler')
end

puts 'coverage provider selection verification passed'
