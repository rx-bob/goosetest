# frozen_string_literal: true

# Independent schema/contract verifier for coverage/goose.json: this parses the real report,
# never trusting the CLI's own summary or model, and checks the documented v1 invariants.
require_relative '../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
repo = FixtureSupport.repo
FixtureSupport.assert(cli.file?, 'goosetest executable is required')

def summary_consistent?(summary)
  return false unless summary.is_a?(Hash)
  return false unless summary['functions'].is_a?(Integer) && summary['covered'].is_a?(Integer) &&
                      summary['hits'].is_a?(Integer)
  return false if summary['functions'].negative? || summary['covered'].negative? ||
                  summary['hits'].negative?
  return false if summary['covered'] > summary['functions']
  scaled = if summary['functions'].zero? || summary['covered'].zero?
             0
           elsif summary['covered'] >= summary['functions']
             10_000
           else
             (summary['covered'] * 10_000) / summary['functions']
           end
  summary['percent'].is_a?(Numeric) && summary['percent'] >= 0 &&
    format('%.2f', summary['percent']) == format('%d.%02d', scaled / 100, scaled % 100)
end

def function_consistent?(entry)
  entry.is_a?(Hash) && entry['qualified_name'].is_a?(String) &&
    !entry['qualified_name'].empty? && !entry['qualified_name'].include?("\u0000") &&
    entry['line'].is_a?(Integer) &&
    entry['line'].positive? && entry['hits'].is_a?(Integer) && entry['hits'] >= 0 &&
    entry['covered'] == entry['hits'].positive?
end

def files_consistent?(files)
  return false unless files.is_a?(Array)
  paths = files.map { |file| file['path'] }
  return false unless paths == paths.sort
  files.all? do |file|
    functions = file['functions']
    file.is_a?(Hash) && file['path'].is_a?(String) &&
      !file['path'].start_with?('/') && !file['path'].include?('/include/') &&
      summary_consistent?(file['summary']) &&
      file['summary']['functions'] == functions.length &&
      file['summary']['hits'] == functions.sum { |entry| entry['hits'] } &&
      file['summary']['covered'] == functions.count { |entry| entry['hits'].positive? } &&
      functions.all? { |entry| function_consistent?(entry) } &&
      functions.map { |entry| entry['qualified_name'] } ==
        functions.map { |entry| entry['qualified_name'] }.sort
  end
end

def verify_report(report, project)
  FixtureSupport.assert(report.is_a?(Hash), 'report is not a JSON object')
  FixtureSupport.assert_equal(1, report['schema_version'], 'schema version')
  FixtureSupport.assert_equal('goosetest', report['tool'], 'tool')
  FixtureSupport.assert(report['generated_at'].is_a?(Integer) && report['generated_at'].positive?,
                        'generated_at is not Unix seconds')
  FixtureSupport.assert_equal(project.to_s, report['project'], 'project path')
  FixtureSupport.assert_equal('debug', report['profile'], 'profile')
  FixtureSupport.assert_equal('all', report['suite'], 'suite')
  FixtureSupport.assert_equal(false, report['filtered'], 'filtered')
  FixtureSupport.assert_equal('', report['filter'], 'filter')
  FixtureSupport.assert_equal(false, report['fail_fast'], 'fail_fast')
  FixtureSupport.assert_equal(false, report['incomplete'], 'incomplete')
  FixtureSupport.assert(%w[exact approximate mixed].include?(report['accuracy']),
                        'accuracy label', report['accuracy'])
  FixtureSupport.assert(report['warnings'].is_a?(Array), 'warnings is not an array')
  FixtureSupport.assert(summary_consistent?(report['summary']), 'top-level summary',
                        report['summary'])
  FixtureSupport.assert(files_consistent?(report['files']), 'file records', report['files'])

  paths = report['files'].map { |file| file['path'] }
  FixtureSupport.assert_includes(paths, 'src/sample.goose', 'compiled Goose file missing')
  FixtureSupport.assert_includes(paths, 'lib/helper.goose', 'transitive relative import missing')
  FixtureSupport.assert(!paths.include?('lib/unrelated.goose'), 'unimported file entered coverage')
  sample = report['files'].find { |file| file['path'] == 'src/sample.goose' }
  called = sample['functions'].find { |entry| entry['qualified_name'] == 'sample::called' }
  uncalled = sample['functions'].find { |entry| entry['qualified_name'] == 'sample::uncalled' }
  FixtureSupport.assert(!called.nil? && called['hits'].positive?, 'called function not covered')
  FixtureSupport.assert(!uncalled.nil? && uncalled['hits'].zero?, 'uncalled function covered')
  FixtureSupport.assert_equal(false, uncalled['covered'], 'uncalled covered flag')

  targets = report['targets']
  FixtureSupport.assert(targets.is_a?(Array), 'targets is not an array')
  FixtureSupport.assert_equal(targets.map { |entry| entry['name'] }.sort,
                              targets.map { |entry| entry['name'] }, 'targets are not sorted')
  target = targets.find { |entry| entry['name'] == 'default' }
  FixtureSupport.assert(!target.nil?, 'default target missing')
  FixtureSupport.assert_equal('debug', target['profile'], 'target profile')
  FixtureSupport.assert(!target['compiler'].empty?, 'target compiler')
  FixtureSupport.assert(%w[llvm gcov unknown].include?(target['backend']), 'target backend')
  FixtureSupport.assert(%w[exact approximate mixed].include?(target['accuracy']),
                        'target accuracy')
  FixtureSupport.assert_equal('complete', target['status'], 'target status')
  FixtureSupport.assert_equal('', target['error'], 'target error')
  FixtureSupport.assert(files_consistent?(target['files']), 'target file records')
  FixtureSupport.assert(summary_consistent?(target['summary']), 'target summary')
  FixtureSupport.assert_equal(report['summary'], target['summary'], 'single-target summary')
  FixtureSupport.assert_equal(report['files'], target['files'], 'single-target files')
end

Dir.mktmpdir('goosetest-coverage-contract-') do |temporary|
  root = Pathname.new(temporary).realpath
  (root / 'goosetest').symlink_to(repo)
  project = root / 'project'
  (project / 'src').mkpath
  (project / 'test').mkpath
  (project / 'lib').mkpath
  (project / 'lib/api.goose').write_text("namespace api;\nimport .helper;\nfn value() -> i64 { return helper::value(); }\n")
  (project / 'lib/helper.goose').write_text("namespace helper;\nfn value() -> i64 { return 7; }\n")
  (project / 'lib/unrelated.goose').write_text("fn other() {}\n")
  (project / 'src/sample.goose').write_text(
    "namespace sample;\nimport lib.api;\nfn called() -> i64 { return api::value(); }\n" \
    "fn uncalled() -> i64 { return 9; }\n"
  )
  (project / 'test/sample_test.goose').write_text(
    "namespace sample_test;\nnamespace gt = goosetest;\nimport goosetest;\nimport src.sample;\n" \
    "fn test_called(t: gt::Test&) { t.assert_eq(7, sample::called()); }\n"
  )
  env = FixtureSupport.environment('GOOSE_HOME' => (root / 'cache').to_s)

  default = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                       chdir: root, env: env, timeout: 600)
  FixtureSupport.assert(default.status.zero?, 'default coverage run failed',
                        [default.stdout, default.stderr])
  report_path = project / 'coverage/goose.json'
  FixtureSupport.assert(report_path.file?, 'default coverage report missing')
  verify_report(FixtureSupport.json_load(report_path), project)
  summary = /Coverage: (\d+)\/(\d+) functions \((\d+\.\d\d)%\) -> coverage\/goose\.json/
            .match(default.stdout)
  FixtureSupport.assert(!summary.nil?, 'summary line format', default.stdout)
  FixtureSupport.assert_equal(FixtureSupport.json_load(report_path)['summary']['covered'],
                              summary[1].to_i, 'summary covered count')
  FixtureSupport.assert_equal(FixtureSupport.json_load(report_path)['summary']['functions'],
                              summary[2].to_i, 'summary function count')

  digest = FixtureSupport.digest(report_path)
  disabled = FixtureSupport.run_capture([cli, 'test', '--project', project, '--no-coverage'],
                                        chdir: root, env: env, timeout: 600)
  FixtureSupport.assert(disabled.status.zero?, '--no-coverage run failed',
                        [disabled.stdout, disabled.stderr])
  FixtureSupport.assert(!disabled.stdout.include?('Coverage:'.b), 'disabled run printed summary')
  FixtureSupport.assert_equal(digest, FixtureSupport.digest(report_path),
                              '--no-coverage modified the report')

  override_path = 'custom/nested/report.json'
  override = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--coverage-output', override_path],
    chdir: root, env: env, timeout: 600
  )
  FixtureSupport.assert(override.status.zero?, 'coverage output override failed',
                        [override.stdout, override.stderr])
  FixtureSupport.assert_includes(override.stdout, override_path, 'override summary path')
  override_file = project / override_path
  FixtureSupport.assert(override_file.file?, 'override report missing')
  verify_report(FixtureSupport.json_load(override_file), project)
  FixtureSupport.assert_equal(digest, FixtureSupport.digest(report_path),
                              'override rewrote the default report')

  blocked = project / 'blocked'
  blocked.write_text('not a directory')
  non_strict = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--coverage-output', 'blocked/out.json'],
    chdir: root, env: env, timeout: 600
  )
  FixtureSupport.assert(non_strict.status.zero?, 'non-strict coverage failure changed status',
                        [non_strict.stdout, non_strict.stderr])
  FixtureSupport.assert_includes(non_strict.stderr, 'WARNING: coverage',
                                 'non-strict coverage warning missing')
  strict = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--coverage-output', 'blocked/out.json',
     '--coverage-strict'],
    chdir: root, env: env, timeout: 600
  )
  FixtureSupport.assert_equal(2, strict.status, 'strict coverage failure status')
  FixtureSupport.assert(strict.stderr.include?('WARNING: coverage'), 'strict warning missing',
                        strict.stderr)
  FixtureSupport.assert(!(blocked / 'out.json').exist?, 'strict run wrote a blocked report')
end

puts 'coverage schema, default/override/disabled/strict contract verified'
