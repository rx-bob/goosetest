# frozen_string_literal: true

# Compiler wrapper mode forwards probes, instruments stages, logs sources, and links the flush shim.
require_relative '../../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
goose = FixtureSupport.which('goose')
real_cc = FixtureSupport.which('clang')
repo = FixtureSupport.repo
FixtureSupport.assert(!goose.nil?, 'goose is required')
FixtureSupport.assert(!real_cc.nil?, 'clang is required')

def recorded(path)
  File.readlines(path).map { |line| JSON.parse(line) }
end

# A prepared cache partition is created empty, so only compiler output proves it was used.
def populated(path)
  path.directory? && !Dir.empty?(path.to_s)
end

Dir.mktmpdir('goosetest-coverage-wrapper-') do |temporary|
  root = Pathname.new(temporary).realpath
  # Cached artifacts live under <cache-root>/<sha256(project realpath)>.
  workspace_of = lambda do |base, project|
    base / Digest::SHA256.hexdigest(project.realpath.to_s)
  end
  source = root / 'trivial.goose'
  source.write_text("fn main() {}\n")
  sample = root / 'sample.c'
  sample.write_text("int value;\n")
  capture = root / 'capture.jsonl'
  child_env = root / 'child-env.jsonl'
  log = root / 'compiled-c.txt'
  shim = root / 'exit.c'
  fake = root / 'fake-cc'
  fake.write_text(<<~'RUBY')
    #!/usr/bin/env ruby
    require 'json'
    File.open(ENV.fetch('GT_FAKE_CAPTURE'), 'a') { |file| file.puts(JSON.generate(ARGV)) }
    names = %w[GOOSETEST_COVERAGE_CC GOOSETEST_COVERAGE_REAL_CC
               GOOSETEST_COVERAGE_PROVIDER GOOSETEST_COVERAGE_LOG
               GOOSETEST_COVERAGE_SHIM LLVM_PROFILE_FILE]
    File.open(ENV.fetch('GT_FAKE_ENV'), 'a') do |file|
      file.puts(JSON.generate(names.to_h { |name| [name, ENV[name]] }))
    end
    if ARGV.include?('--version')
      puts 'fake clang version 1.0'
      exit 0
    end
    exit 0
  RUBY
  fake.chmod(0o755)
  base_env = FixtureSupport.environment(
    'GOOSETEST_COVERAGE_CC' => '1',
    'GOOSETEST_COVERAGE_REAL_CC' => fake.to_s,
    'GOOSETEST_COVERAGE_PROVIDER' => 'llvm',
    'GOOSETEST_COVERAGE_LOG' => log.to_s,
    'GOOSETEST_COVERAGE_SHIM' => shim.to_s,
    'GT_FAKE_CAPTURE' => capture.to_s,
    'GT_FAKE_ENV' => child_env.to_s
  )

  parent_coverage_cc = ENV['GOOSETEST_COVERAGE_CC']
  capture.write_text('')
  probe = FixtureSupport.run_capture([cli, '--version'], chdir: root, env: base_env, timeout: 30)
  FixtureSupport.assert(probe.status.zero?, 'probe failed', probe.stderr)
  FixtureSupport.assert_includes(probe.stdout, 'fake clang version 1.0')
  FixtureSupport.assert_equal([['--version']], recorded(capture), 'probe was instrumented')
  observed = JSON.parse(File.readlines(child_env).first)
  FixtureSupport.assert_equal('1', observed['GOOSETEST_COVERAGE_CC'], 'compiler child missing coverage mode')
  FixtureSupport.assert_equal('llvm', observed['GOOSETEST_COVERAGE_PROVIDER'], 'compiler child provider')
  FixtureSupport.assert_equal(fake.to_s, observed['GOOSETEST_COVERAGE_REAL_CC'], 'compiler child real compiler')
  FixtureSupport.assert_equal(log.to_s, observed['GOOSETEST_COVERAGE_LOG'], 'compiler child log')
  FixtureSupport.assert_equal(shim.to_s, observed['GOOSETEST_COVERAGE_SHIM'], 'compiler child shim')
  FixtureSupport.assert(observed['LLVM_PROFILE_FILE'].nil?, 'compiler child received profile path')
  FixtureSupport.assert_equal(parent_coverage_cc, ENV['GOOSETEST_COVERAGE_CC'],
                              'parent environment was mutated')

  capture.write_text('')
  compile = FixtureSupport.run_capture(
    [cli, '-O2', '-c', 'sample.c', '-o', 'sample.o'], chdir: root, env: base_env, timeout: 30
  )
  FixtureSupport.assert(compile.status.zero?, 'compile failed', compile.stderr)
  compile_args = recorded(capture).fetch(0)
  FixtureSupport.assert_includes(compile_args, '-fprofile-instr-generate')
  FixtureSupport.assert_includes(compile_args, '-fcoverage-mapping')
  FixtureSupport.assert(!compile_args.include?(shim.to_s), 'compile included shim')

  capture.write_text('')
  link = FixtureSupport.run_capture(
    [cli, '-O2', 'sample.c', '-o', 'trivial'], chdir: root, env: base_env, timeout: 30
  )
  FixtureSupport.assert(link.status.zero?, 'link failed', link.stderr)
  link_args = recorded(capture).fetch(0)
  FixtureSupport.assert_includes(link_args, '-fprofile-instr-generate')
  FixtureSupport.assert_includes(link_args, '-fcoverage-mapping')
  FixtureSupport.assert_equal(shim.to_s, link_args.last, 'link omitted shim')
  FixtureSupport.assert_includes(shim.read_text, '__llvm_profile_write_file')
  FixtureSupport.assert_includes(shim.read_text, '_Exit')
  FixtureSupport.assert(File.size(log) <= 8 * 1024 * 1024, 'log exceeded budget')
  FixtureSupport.assert(!log.read_text.empty?, 'log is empty')
  FixtureSupport.assert(log.read_text.lines.all? { |line| line.start_with?('/') && line.end_with?(".c\n") },
                         'log path is not absolute C')

  missing = base_env.merge('GOOSETEST_COVERAGE_REAL_CC' => (root / 'missing-cc').to_s)
  failed = FixtureSupport.run_capture([cli, '--version'], chdir: root, env: missing, timeout: 30)
  FixtureSupport.assert_equal(2, failed.status, 'missing compiler status')
  FixtureSupport.assert_includes(failed.stderr, 'cannot execute real compiler')

  recursive = base_env.merge('GOOSETEST_COVERAGE_REAL_CC' => cli.to_s)
  looped = FixtureSupport.run_capture([cli, '--version'], chdir: root, env: recursive, timeout: 30)
  FixtureSupport.assert_equal(2, looped.status, 'recursion status')
  FixtureSupport.assert(looped.stderr.include?('points at goosetest itself') ||
                        looped.stderr.include?('cannot execute real compiler'),
                        'missing recursion diagnostic', looped.stderr)

  app = root / 'trivial'
  e2e_log = root / 'e2e.log'
  e2e_shim = root / 'e2e-exit.c'
  covered = FixtureSupport.environment(
    'GOOSETEST_COVERAGE_CC' => '1',
    'GOOSETEST_COVERAGE_REAL_CC' => real_cc,
    'GOOSETEST_COVERAGE_PROVIDER' => 'llvm',
    'GOOSETEST_COVERAGE_LOG' => e2e_log.to_s,
    'GOOSETEST_COVERAGE_SHIM' => e2e_shim.to_s
  )
  built = FixtureSupport.run_capture(
    [goose, 'build', '--debug', '--cc', cli, source, '-o', app], chdir: root, env: covered, timeout: 120
  )
  FixtureSupport.assert(built.status.zero?, 'covered goose build failed', [built.stdout, built.stderr])
  FixtureSupport.assert(e2e_log.file? && !e2e_log.read_text.empty?, 'covered build wrote no log')
  FixtureSupport.assert(e2e_shim.file?, 'covered build wrote no shim')
  executed = FixtureSupport.run_capture([app], chdir: root, timeout: 30)
  FixtureSupport.assert(executed.status.zero?, 'covered executable failed', executed.stderr)

  plain = root / 'trivial-plain'
  uncovered = FixtureSupport.without_environment(%w[
    GOOSETEST_COVERAGE_CC GOOSETEST_COVERAGE_REAL_CC GOOSETEST_COVERAGE_PROVIDER
    GOOSETEST_COVERAGE_LOG GOOSETEST_COVERAGE_SHIM
  ])
  plain_build = FixtureSupport.run_capture(
    [goose, 'build', '--debug', source, '-o', plain], chdir: root, env: uncovered, timeout: 120
  )
  FixtureSupport.assert(plain_build.status.zero?, 'plain goose build failed',
                        [plain_build.stdout, plain_build.stderr])
  plain_run = FixtureSupport.run_capture([plain], chdir: root, timeout: 30)
  FixtureSupport.assert(plain_run.status.zero?, 'plain executable failed', plain_run.stderr)

  (root / 'goosetest').symlink_to(repo)
  project = root / 'coverage-project'
  (project / 'src').mkdir(parents: true)
  (project / 'test').mkdir
  (project / 'src/sample.goose').write_text(
    "namespace sample;\nfn called() -> i64 { return 7; }\n" \
    "fn uncalled() -> i64 { return 9; }\n"
  )
  (project / 'test/sample_test.goose').write_text(
    "namespace sample_test;\nimport goosetest;\nimport src.sample;\n" \
    "fn test_called(t: goosetest::Test&) { t.assert_eq(7, sample::called()); }\n"
  )
  cache_base = root / 'workspace'
  cache_base.mkpath
  coverage_env = FixtureSupport.environment(
    'GOOSE_HOME' => (root / 'coverage-cache').to_s,
    'GOOSETEST_CACHE' => cache_base.to_s
  )
  default_run = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                           chdir: root, env: coverage_env, timeout: 300)
  FixtureSupport.assert(default_run.status.zero?, 'default coverage run failed',
                        [default_run.stdout, default_run.stderr])
  summary = /Coverage: (\d+)\/(\d+) functions \((\d+\.\d\d)%\) -> coverage\/goose\.json/
            .match(default_run.stdout)
  FixtureSupport.assert(!summary.nil?, 'coverage summary format', default_run.stdout)
  report_path = project / 'coverage/goose.json'
  FixtureSupport.assert(report_path.file?, 'default coverage report missing')
  report = FixtureSupport.json_load(report_path)
  FixtureSupport.assert_equal(1, report['schema_version'], 'coverage schema')
  FixtureSupport.assert_equal('goosetest', report['tool'], 'coverage tool')
  FixtureSupport.assert(report['summary']['functions'] >= 2, 'coverage denominator')
  FixtureSupport.assert(report['summary']['covered'] >= 1, 'coverage hits')
  FixtureSupport.assert_equal(report['summary']['covered'], summary[1].to_i,
                              'summary covered count')
  FixtureSupport.assert_equal(report['summary']['functions'], summary[2].to_i,
                              'summary function count')
  paths = report['files'].map { |file| file['path'] }
  FixtureSupport.assert_includes(paths, 'src/sample.goose', 'compiled file missing')
  target = report['targets'].find { |entry| entry['name'] == 'default' }
  FixtureSupport.assert(!target.nil?, 'default target missing')
  FixtureSupport.assert_equal('llvm', target['backend'], 'target backend')
  FixtureSupport.assert_equal('complete', target['status'], 'target status')
  sample = report['files'].find { |file| file['path'] == 'src/sample.goose' }
  called = sample['functions'].find { |entry| entry['qualified_name'] == 'sample::called' }
  uncalled = sample['functions'].find { |entry| entry['qualified_name'] == 'sample::uncalled' }
  FixtureSupport.assert(!called.nil? && called['hits'].positive?, 'called function not covered')
  FixtureSupport.assert(!uncalled.nil? && uncalled['hits'].zero?, 'uncalled function covered')

  digest = FixtureSupport.digest(report_path)
  no_coverage = FixtureSupport.run_capture([cli, 'test', '--project', project, '--no-coverage'],
                                           chdir: root, env: coverage_env, timeout: 300)
  FixtureSupport.assert(no_coverage.status.zero?, '--no-coverage run failed',
                        [no_coverage.stdout, no_coverage.stderr])
  FixtureSupport.assert(!no_coverage.stdout.include?('Coverage:'.b), 'disabled run printed summary')
  FixtureSupport.assert_equal(digest, FixtureSupport.digest(report_path),
                              'disabled run modified the report')

  custom = project / 'custom/nested/report.json'
  override = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--coverage-output', 'custom/nested/report.json'],
    chdir: root, env: coverage_env, timeout: 300
  )
  FixtureSupport.assert(override.status.zero?, 'coverage output override failed',
                        [override.stdout, override.stderr])
  FixtureSupport.assert(custom.file?, 'coverage output override missing')
  FixtureSupport.assert_includes(override.stdout, 'custom/nested/report.json',
                                 'summary omitted override path')

  blocked = project / 'blocked'
  blocked.write_text('not a directory')
  non_strict = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--coverage-output', 'blocked/out.json'],
    chdir: root, env: coverage_env, timeout: 300
  )
  FixtureSupport.assert(non_strict.status.zero?, 'non-strict coverage failure changed status',
                        [non_strict.stdout, non_strict.stderr])
  FixtureSupport.assert_includes(non_strict.stderr, 'WARNING: coverage',
                                 'coverage failure warning missing')
  FixtureSupport.assert_includes(non_strict.stdout, 'Coverage: ',
                                 'failed report write omitted the summary')
  FixtureSupport.assert_includes(non_strict.stdout, '-> blocked/out.json',
                                 'failed report write omitted the requested path')
  strict = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--coverage-output', 'blocked/out.json',
     '--coverage-strict'], chdir: root, env: coverage_env, timeout: 300
  )
  FixtureSupport.assert_equal(2, strict.status, 'strict coverage failure status')

  # Two configured targets prove per-target isolation, the union denominator, and
  # reproducible bytes. The fixture keeps Goose text in .goose.data until materialized.
  multi_fixture = repo / 'integration/fixtures/coverage/multi_target'
  materialize = lambda do |name|
    destination = root / name
    FixtureSupport.materialize_templates(multi_fixture, destination)
    FixtureSupport.copy_file(multi_fixture / 'goosetest.json', destination / 'goosetest.json')
    destination
  end
  multi_project = materialize.call('multi-project')
  reproducible = coverage_env.merge('SOURCE_DATE_EPOCH' => '1700000000')
  union_run = FixtureSupport.run_capture([cli, 'test', '--project', multi_project],
                                         chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert(union_run.status.zero?, 'multi-target run failed',
                        [union_run.stdout, union_run.stderr])
  union_path = multi_project / 'coverage/goose.json'
  FixtureSupport.assert(union_path.file?, 'multi-target report missing')
  union_report = FixtureSupport.json_load(union_path)
  FixtureSupport.assert_equal(%w[core extra], union_report['targets'].map { |entry| entry['name'] },
                              'per-target records')
  FixtureSupport.assert_equal(2, union_report['summary']['functions'], 'union denominator')
  FixtureSupport.assert_equal(1, union_report['summary']['covered'], 'union covered functions')
  FixtureSupport.assert(union_report['warnings'].empty?, 'union reported ambiguous functions',
                        union_report['warnings'])
  union = union_report['files'].to_h do |file|
    [file['path'], file['functions'].to_h { |entry| [entry['qualified_name'], entry['hits']] }]
  end
  FixtureSupport.assert_equal(2, union.fetch('src/shared.goose').fetch('shared::used'),
                              'shared hits summed')
  FixtureSupport.assert_equal(0, union.fetch('src/shared.goose').fetch('shared::unused'),
                              'uncalled shared function counted')
  union_digest = FixtureSupport.digest(union_path)
  repeated = FixtureSupport.run_capture([cli, 'test', '--project', multi_project],
                                        chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert(repeated.status.zero?, 'repeated multi-target run failed', repeated.stderr)
  FixtureSupport.assert_equal(union_digest, FixtureSupport.digest(union_path),
                              'repeated run is not byte-identical')
  selected_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', multi_project, '--target', 'core'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert(selected_run.status.zero?, 'selected multi-target run failed',
                        selected_run.stderr)
  selected_report = FixtureSupport.json_load(union_path)
  FixtureSupport.assert_equal(['core'], selected_report['targets'].map { |entry| entry['name'] },
                              'unselected target appeared')
  FixtureSupport.assert_equal(['src/shared.goose'],
                              selected_report['files'].map { |entry| entry['path'] },
                              'unselected target contributed files')

  # A filter and a non-default suite are recorded literally, and strict mode leaves a
  # clean run at status 0.
  filtered_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', multi_project, '--target', 'core', '--filter', '::test_shared',
     '--suite', 'unit', '--coverage-strict'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert(filtered_run.status.zero?, 'filtered strict run failed',
                        [filtered_run.stdout, filtered_run.stderr])
  filtered_report = FixtureSupport.json_load(union_path)
  FixtureSupport.assert_equal(['core'], filtered_report['targets'].map { |entry| entry['name'] },
                              'filtered target set')
  FixtureSupport.assert_equal(true, filtered_report['filtered'], 'filtered flag')
  FixtureSupport.assert_equal('::test_shared', filtered_report['filter'], 'filter literal')
  FixtureSupport.assert_equal('unit', filtered_report['suite'], 'suite literal')
  FixtureSupport.assert_equal(false, filtered_report['incomplete'], 'filtered run incomplete')
  FixtureSupport.assert_equal(1, filtered_report['summary']['covered'], 'filtered covered')
  FixtureSupport.assert_equal(1, filtered_report['summary']['hits'], 'filtered hits')
  filtered_shared = filtered_report['files'].find { |entry| entry['path'] == 'src/shared.goose' }
  filtered_used = filtered_shared['functions'].find do |entry|
    entry['qualified_name'] == 'shared::used'
  end
  FixtureSupport.assert_equal(1, filtered_used['hits'], 'filtered run lost executed hits')

  # A fail-fast stop leaves later targets out of targets[] but marks the run incomplete.
  fail_fast_project = materialize.call('fail-fast-project')
  core_test = fail_fast_project / 'test/core/core_test.goose'
  core_test.write_text(core_test.read_text +
                       "\nfn test_failure(t: goosetest::Test&) {\n    t.assert_eq(1, 2);\n}\n")
  fail_fast_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', fail_fast_project, '--fail-fast'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert_equal(1, fail_fast_run.status, 'fail-fast run status')
  FixtureSupport.assert_includes(fail_fast_run.stdout, 'TARGET extra PROFILE debug: NOT RUN')
  fail_fast_report = FixtureSupport.json_load(fail_fast_project / 'coverage/goose.json')
  FixtureSupport.assert_equal(true, fail_fast_report['fail_fast'], 'fail_fast flag')
  FixtureSupport.assert_equal(true, fail_fast_report['incomplete'], 'fail-fast incomplete')
  FixtureSupport.assert_equal(['core'],
                              fail_fast_report['targets'].map { |entry| entry['name'] },
                              'skipped target recorded')
  FixtureSupport.assert_equal(2, fail_fast_report['summary']['functions'],
                              'fail-fast lost the executed target data')
  FixtureSupport.assert(fail_fast_report['files'].none? { |entry| entry['path'] == 'extra.goose' },
                        'skipped target contributed files')

  # A crash after the test work keeps the profiles already flushed, marks the target
  # partial with a deterministic error, and never keeps the previous run's numbers.
  partial_project = materialize.call('partial-project')
  partial_test = partial_project / 'test/core/core_test.goose'
  partial_test.write_text(<<~'GOOSE')
    namespace core_only_test;

    import goosetest;
    import src.shared;

    fn test_shared(t: goosetest::Test&) {
        t.assert_eq(7, shared::used());
        exit(0);
    }
  GOOSE
  crash_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', partial_project, '--target', 'core'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert_equal(2, crash_run.status, 'crash run status')
  partial_path = partial_project / 'coverage/goose.json'
  crash_report = FixtureSupport.json_load(partial_path)
  FixtureSupport.assert_equal(true, crash_report['incomplete'], 'crash run complete')
  crash_target = crash_report['targets'].first
  FixtureSupport.assert_equal('core', crash_target['name'], 'crash target')
  FixtureSupport.assert_equal('incomplete', crash_target['status'], 'crash target status')
  FixtureSupport.assert_equal('target ended before the run completed', crash_target['error'],
                              'crash target error')
  shared_file = crash_report['files'].find { |entry| entry['path'] == 'src/shared.goose' }
  shared_used = shared_file['functions'].find { |entry| entry['qualified_name'] == 'shared::used' }
  FixtureSupport.assert_equal(1, shared_used['hits'], 'crash lost partial hits')

  # A deadline kill produces no profiles at all: the report still explains the target,
  # and the data from the earlier partial run is gone rather than stale.
  partial_test.write_text(<<~'GOOSE')
    namespace core_only_test;

    import goosetest;
    import os;
    import src.shared;

    fn test_slow(t: goosetest::Test&) {
        t.assert_eq(7, shared::used());
        sleep(5.0);
    }
  GOOSE
  deadline_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', partial_project, '--target', 'core', '--run-timeout-seconds', '1'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert_equal(2, deadline_run.status, 'deadline run status')
  deadline_report = FixtureSupport.json_load(partial_path)
  FixtureSupport.assert_equal(true, deadline_report['incomplete'], 'deadline run complete')
  deadline_target = deadline_report['targets'].first
  FixtureSupport.assert_equal('incomplete', deadline_target['status'], 'deadline target status')
  FixtureSupport.assert_equal('target exceeded its deadline before the run completed',
                              deadline_target['error'], 'deadline target error')
  shared_file = deadline_report['files'].find { |entry| entry['path'] == 'src/shared.goose' }
  shared_used = shared_file['functions'].find { |entry| entry['qualified_name'] == 'shared::used' }
  FixtureSupport.assert_equal(0, shared_used['hits'], 'deadline kept stale hits')

  # An enabled run whose provider data never appears replaces a previous success with an
  # explicit incomplete report; the passing test status survives unless strict is set.
  no_data_project = materialize.call('no-data-project')
  warm_run = FixtureSupport.run_capture([cli, 'test', '--project', no_data_project],
                                        chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert(warm_run.status.zero?, 'no-data warm run failed',
                        [warm_run.stdout, warm_run.stderr])
  no_data_path = no_data_project / 'coverage/goose.json'
  warm_report = FixtureSupport.json_load(no_data_path)
  FixtureSupport.assert_equal(2, warm_report['summary']['functions'], 'warm report denominator')
  FixtureSupport.assert_equal(false, warm_report['incomplete'], 'warm report incomplete')
  tool_path = root / 'coverage-tools'
  tool_path.mkpath
  [goose, real_cc].each { |tool| (tool_path / File.basename(tool)).symlink_to(tool) }
  without_tools = coverage_env.merge('PATH' => tool_path.to_s)
  no_data_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', no_data_project, '--target', 'core'],
    chdir: root, env: without_tools, timeout: 600
  )
  FixtureSupport.assert(no_data_run.status.zero?, 'no-data run changed the test status',
                        [no_data_run.stdout, no_data_run.stderr])
  FixtureSupport.assert_includes(no_data_run.stderr,
                                 'WARNING: coverage core: llvm-profdata or llvm-cov is unavailable',
                                 'provider warning missing')
  no_data_report = FixtureSupport.json_load(no_data_path)
  FixtureSupport.assert_equal(true, no_data_report['incomplete'], 'no-data report complete')
  FixtureSupport.assert_equal(0, no_data_report['summary']['functions'],
                              'no-data report kept stale functions')
  FixtureSupport.assert(no_data_report['files'].empty?, 'no-data report kept stale files')
  no_data_target = no_data_report['targets'].first
  FixtureSupport.assert_equal('failed', no_data_target['status'], 'no-data target status')
  FixtureSupport.assert_equal('llvm-profdata or llvm-cov is unavailable', no_data_target['error'],
                              'no-data target error')
  strict_no_data = FixtureSupport.run_capture(
    [cli, 'test', '--project', no_data_project, '--target', 'core', '--coverage-strict'],
    chdir: root, env: without_tools, timeout: 600
  )
  FixtureSupport.assert_equal(2, strict_no_data.status, 'strict no-data status')
  FixtureSupport.assert_equal(true, FixtureSupport.json_load(no_data_path)['incomplete'],
                              'strict no-data report complete')

  # A selected target that fails before coverage preparation still gets one honest record:
  # a blocked cache directory for one target keeps the sibling's data, marks the run
  # incomplete, and never leaves the report claiming completion.
  blocked_cache = root / 'blocked-cache'
  blocked_project = materialize.call('blocked-target-project')
  blocked_target_root = workspace_of.call(blocked_cache, blocked_project)
  (blocked_target_root / 'goose_home/extra').mkpath
  (blocked_target_root / 'goose_home/extra/debug-coverage').write_text('not a directory')
  blocked_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', blocked_project, '--cache-root', blocked_cache.to_s],
    chdir: root, env: coverage_env, timeout: 600
  )
  FixtureSupport.assert_equal(2, blocked_run.status, 'pre-coverage failure status')
  blocked_report = FixtureSupport.json_load(blocked_project / 'coverage/goose.json')
  FixtureSupport.assert_equal(true, blocked_report['incomplete'],
                              'pre-coverage failure report complete')
  FixtureSupport.assert_equal(%w[core extra],
                              blocked_report['targets'].map { |entry| entry['name'] },
                              'pre-coverage target list')
  blocked_targets = blocked_report['targets'].to_h { |entry| [entry['name'], entry] }
  FixtureSupport.assert_equal('complete', blocked_targets.fetch('core')['status'],
                              'sibling target status')
  FixtureSupport.assert_equal('failed', blocked_targets.fetch('extra')['status'],
                              'pre-coverage failed status')
  FixtureSupport.assert_equal('cannot create the workspace cache directories',
                              blocked_targets.fetch('extra')['error'],
                              'pre-coverage target stage cause')
  FixtureSupport.assert(blocked_targets.fetch('extra')['compiler'] != '',
                        'pre-coverage record dropped the prepared compiler')
  FixtureSupport.assert_equal('llvm', blocked_targets.fetch('extra')['backend'],
                              'pre-coverage record dropped the prepared backend')
  FixtureSupport.assert_equal(2, blocked_report['summary']['functions'],
                              'pre-coverage run lost sibling data')
  FixtureSupport.assert_equal(1, blocked_report['summary']['covered'],
                              'pre-coverage run lost sibling coverage')
  FixtureSupport.assert_includes(blocked_run.stdout,
                                 'TARGET extra PROFILE debug: incomplete (status 2)',
                                 'CLI summary inconsistent with the report')

  # When every selected target fails before coverage, the report still records both instead
  # of falling back to targets:[] with no identity.
  blocked_all = root / 'blocked-cache-all'
  blocked_all_project = materialize.call('blocked-all-project')
  blocked_all_root = workspace_of.call(blocked_all, blocked_all_project)
  %w[core extra].each do |name|
    (blocked_all_root / 'goose_home' / name).mkpath
    (blocked_all_root / 'goose_home' / name / 'debug-coverage').write_text('not a directory')
  end
  blocked_all_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', blocked_all_project, '--cache-root', blocked_all.to_s],
    chdir: root, env: coverage_env, timeout: 600
  )
  FixtureSupport.assert_equal(2, blocked_all_run.status, 'all-target pre-coverage status')
  blocked_all_report = FixtureSupport.json_load(blocked_all_project / 'coverage/goose.json')
  FixtureSupport.assert_equal(true, blocked_all_report['incomplete'],
                              'all-target report complete')
  FixtureSupport.assert_equal(%w[core extra],
                              blocked_all_report['targets'].map { |entry| entry['name'] },
                              'all-target records missing')
  FixtureSupport.assert(blocked_all_report['targets'].all? { |entry| entry['status'] == 'failed' },
                        'all-target statuses')
  FixtureSupport.assert(
    blocked_all_report['targets'].all? { |entry| entry['error'] == 'cannot create the workspace cache directories' },
    'all-target stage causes'
  )
  FixtureSupport.assert_equal(0, blocked_all_report['summary']['functions'],
                              'all-target denominator')
  FixtureSupport.assert(blocked_all_report['files'].empty?, 'all-target files')

  # An invalid identifier is rejected during generation, before the ephemeral root is written:
  # the previous success becomes one failed target record with no provider scratch, and
  # --no-coverage leaves that report untouched.
  stale_project = materialize.call('stale-project')
  stale_path = stale_project / 'coverage/goose.json'
  warm = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                    chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert(warm.status.zero?, 'stale warm run failed', warm.stderr)
  FixtureSupport.assert_equal(false, FixtureSupport.json_load(stale_path)['incomplete'],
                              'warm report not complete')
  long_name = "test_#{'x' * 60}"
  (stale_project / 'test/core/core_test.goose').write_text(<<~GOOSE)
    namespace core_only_test;

    import goosetest;
    import src.shared;

    fn #{long_name}(t: goosetest::Test&) {
        t.assert_eq(7, shared::used());
    }
  GOOSE
  overlong = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                        chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert_equal(2, overlong.status, 'overlong identifier status')
  FixtureSupport.assert_includes(overlong.stderr, 'test identifier exceeds 48 bytes',
                                 'overlong identifier diagnostic')
  FixtureSupport.assert(!(stale_project / '.goosetest_runner.goose').exist?,
                        'generation failure wrote an ephemeral root')
  overlong_report = FixtureSupport.json_load(stale_path)
  FixtureSupport.assert_equal(true, overlong_report['incomplete'], 'generation report complete')
  FixtureSupport.assert_equal(%w[core extra],
                              overlong_report['targets'].map { |entry| entry['name'] },
                              'generation failure lost a target record')
  overlong_targets = overlong_report['targets'].to_h { |entry| [entry['name'], entry] }
  FixtureSupport.assert_equal('failed', overlong_targets.fetch('core')['status'],
                              'generation failure target status')
  FixtureSupport.assert_equal('test generation failed', overlong_targets.fetch('core')['error'],
                              'generation failure target error')
  FixtureSupport.assert_equal('complete', overlong_targets.fetch('extra')['status'],
                              'generation failure stopped the sibling target')
  FixtureSupport.assert_equal(2, overlong_report['summary']['functions'],
                              'generation failure kept stale functions')
  FixtureSupport.assert_equal(1, overlong_report['summary']['covered'],
                              'generation failure kept stale coverage')
  FixtureSupport.assert(overlong_report['warnings'].empty?, 'generation failure warned')
  overlong_digest = FixtureSupport.digest(stale_path)
  plain_abort = FixtureSupport.run_capture(
    [cli, 'test', '--project', stale_project, '--no-coverage'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert_equal(2, plain_abort.status, 'no-coverage preflight status')
  FixtureSupport.assert_equal(overlong_digest, FixtureSupport.digest(stale_path),
                              '--no-coverage touched the report')

  (stale_project / 'test/core/core_test.goose').write_text(<<~'GOOSE')
    namespace core_only_test;

    import goosetest;
    import src.shared;

    fn test_shared(t: goosetest::Test&) {
        t.assert_eq(7, shared::used());
    }
  GOOSE
  warm_again = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                          chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert(warm_again.status.zero?, 'stale warm rerun failed', warm_again.stderr)
  zero = FixtureSupport.run_capture(
    [cli, 'test', '--project', stale_project, '--filter', '::no_such_test'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert_equal(2, zero.status, 'zero-match status')
  zero_report = FixtureSupport.json_load(stale_path)
  FixtureSupport.assert_equal(true, zero_report['incomplete'], 'zero-match report complete')
  FixtureSupport.assert_equal('::no_such_test', zero_report['filter'],
                              'zero-match lost the filter')
  FixtureSupport.assert(zero_report['targets'].empty?, 'zero-match claimed targets')
  FixtureSupport.assert_equal(1, zero_report['warnings'].length, 'zero-match warning count')
  FixtureSupport.assert_equal('run_incomplete', zero_report['warnings'].first['code'],
                              'zero-match warning code')

  # A usage error after the test command is recognized replaces the stale report too; an
  # error before the command cannot be attributed to a run and leaves the report untouched.
  usage_warm = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                          chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert(usage_warm.status.zero?, 'usage warm run failed', usage_warm.stderr)
  FixtureSupport.assert_equal(false, FixtureSupport.json_load(stale_path)['incomplete'],
                              'usage warm report not complete')
  duplicate = FixtureSupport.run_capture(
    [cli, 'test', '--project', stale_project, '--target', 'core', '--target', 'core'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert_equal(2, duplicate.status, 'duplicate target status')
  FixtureSupport.assert_includes(duplicate.stderr, '--target name may occur only once',
                                 'duplicate target diagnostic')
  duplicate_report = FixtureSupport.json_load(stale_path)
  FixtureSupport.assert_equal(true, duplicate_report['incomplete'],
                              'duplicate target left the stale report')
  FixtureSupport.assert(duplicate_report['targets'].empty?, 'duplicate target claimed targets')
  FixtureSupport.assert_equal(1, duplicate_report['warnings'].length,
                              'duplicate target warning count')
  FixtureSupport.assert_equal('run_incomplete', duplicate_report['warnings'].first['code'],
                              'duplicate target warning code')

  # While another run holds the project lock, an aborted run must not replace that run's
  # report: it warns and leaves the document alone.
  lock_warm = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                         chdir: root, env: reproducible, timeout: 600)
  FixtureSupport.assert(lock_warm.status.zero?, 'lock warm run failed', lock_warm.stderr)
  locked_digest = FixtureSupport.digest(stale_path)
  lock = File.open((workspace_of.call(cache_base, stale_project) / 'lock').to_s, File::RDONLY)
  FixtureSupport.assert_equal(0, lock.flock(File::LOCK_EX | File::LOCK_NB),
                              'could not hold the project lock')
  begin
    contended = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                           chdir: root, env: reproducible, timeout: 600)
  ensure
    lock.flock(File::LOCK_UN)
    lock.close
  end
  FixtureSupport.assert_equal(2, contended.status, 'lock contention status')
  FixtureSupport.assert_includes(contended.stderr, 'another goosetest run holds the execution lock',
                                 'lock contention diagnostic')
  FixtureSupport.assert_equal(locked_digest, FixtureSupport.digest(stale_path),
                              'lock contention replaced the active report')
  FixtureSupport.assert(!contended.stderr.include?('WARNING: coverage run_incomplete'),
                        'lock contention wrote an abort warning')

  # Default runs are byte-identical apart from generated_at; reproducible bytes require a
  # fixed SOURCE_DATE_EPOCH (the union block above already proved that case).
  default_one = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                           chdir: root, env: coverage_env, timeout: 600)
  FixtureSupport.assert(default_one.status.zero?, 'default run one failed', default_one.stderr)
  first_bytes = stale_path.read_text
  sleep 1
  default_two = FixtureSupport.run_capture([cli, 'test', '--project', stale_project],
                                           chdir: root, env: coverage_env, timeout: 600)
  FixtureSupport.assert(default_two.status.zero?, 'default run two failed', default_two.stderr)
  second_bytes = stale_path.read_text
  normalize = ->(text) { text.gsub(/"generated_at":\d+/, '"generated_at":0') }
  FixtureSupport.assert_equal(normalize.call(first_bytes), normalize.call(second_bytes),
                              'default runs differed beyond generated_at')
  FixtureSupport.assert(JSON.parse(first_bytes)['generated_at'] > 1_700_000_000,
                        'default generated_at is not the wall clock')

  # SOURCE_DATE_EPOCH is validated to the compiler's own range before any build, so a typo
  # reports a usage error instead of failing inside clang.
  epoch_project = materialize.call('epoch-project')
  { 'abc' => 2, '-1' => 2, '' => 2, '01700000000' => 2, '253402300800' => 2 }.each do |value, status|
    epoch_run = FixtureSupport.run_capture(
      [cli, 'test', '--project', epoch_project],
      chdir: root, env: coverage_env.merge('SOURCE_DATE_EPOCH' => value), timeout: 600
    )
    FixtureSupport.assert_equal(status, epoch_run.status, "SOURCE_DATE_EPOCH=#{value} status")
    FixtureSupport.assert_includes(epoch_run.stderr, 'SOURCE_DATE_EPOCH must be',
                                   "SOURCE_DATE_EPOCH=#{value} diagnostic")
    FixtureSupport.assert(!epoch_run.stdout.include?('compiling the runtime'),
                          "SOURCE_DATE_EPOCH=#{value} reached a build")
  end
  max_epoch = FixtureSupport.run_capture(
    [cli, 'test', '--project', epoch_project],
    chdir: root, env: coverage_env.merge('SOURCE_DATE_EPOCH' => '253402300799'), timeout: 600
  )
  FixtureSupport.assert(max_epoch.status.zero?, 'max epoch rejected', max_epoch.stderr)
  FixtureSupport.assert_equal(
    253402300799,
    FixtureSupport.json_load(epoch_project / 'coverage/goose.json')['generated_at'],
    'max epoch not recorded'
  )

  # A selected target filtered down to zero cases stays absent, makes no compiler call, and
  # leaves the run complete. Stale profiles: flat files are cleaned, a deep nested profile
  # is never read (hits stay 1), and another target's directory is untouched.
  excluded_project = materialize.call('excluded-project')
  excluded_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', excluded_project, '--target', 'core', '--target', 'extra',
     '--filter', 'core_only_test'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert(excluded_run.status.zero?, 'excluded run failed', excluded_run.stderr)
  FixtureSupport.assert_includes(excluded_run.stdout,
                                 'TARGET extra: selection excluded; no compiler call',
                                 'excluded target ran')
  excluded_report = FixtureSupport.json_load(excluded_project / 'coverage/goose.json')
  FixtureSupport.assert_equal(['core'], excluded_report['targets'].map { |entry| entry['name'] },
                              'excluded target recorded')
  FixtureSupport.assert_equal(false, excluded_report['incomplete'], 'excluded run incomplete')
  excluded_ws = workspace_of.call(cache_base, excluded_project)
  FixtureSupport.assert(!(excluded_ws / 'goose_home/extra').exist?,
                        'excluded target compiler cache created')
  profile_dir = excluded_ws / 'coverage/core/debug/profiles'
  (profile_dir / 'deep').mkpath
  (profile_dir / 'stale.profraw').write_text('stale')
  (profile_dir / 'stale.profdata').write_text('stale')
  (profile_dir / 'deep/old.profraw').write_text('deep')
  (profile_dir / 'deep/old.gcda').write_text('deep')
  extra_profile = excluded_ws / 'coverage/extra/debug/profiles'
  extra_profile.mkpath
  (extra_profile / 'keep.profraw').write_text('other')
  stale_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', excluded_project, '--target', 'core'],
    chdir: root, env: reproducible, timeout: 600
  )
  FixtureSupport.assert(stale_run.status.zero?, 'stale profile run failed', stale_run.stderr)
  FixtureSupport.assert(!(profile_dir / 'stale.profraw').exist?, 'flat stale profraw survived')
  FixtureSupport.assert(!(profile_dir / 'stale.profdata').exist?, 'flat stale profdata survived')
  FixtureSupport.assert((profile_dir / 'deep/old.profraw').exist?, 'nested profile deleted')
  FixtureSupport.assert(!(profile_dir / 'deep/old.gcda').exist?, 'nested gcda survived')
  FixtureSupport.assert((extra_profile / 'keep.profraw').exist?, 'other target cleaned')
  stale_report = FixtureSupport.json_load(excluded_project / 'coverage/goose.json')
  stale_shared = stale_report['files'].find { |entry| entry['path'] == 'src/shared.goose' }
  stale_used = stale_shared['functions'].find { |entry| entry['qualified_name'] == 'shared::used' }
  FixtureSupport.assert_equal(1, stale_used['hits'], 'stale profile contributed hits')

  # A coverage run whose preparation fails builds plain objects into the plain partition,
  # so the instrumented partition never holds an uninstrumented build.
  corner_project = materialize.call('corner-project')
  corner_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', corner_project],
    chdir: root, env: coverage_env.merge('PATH' => tool_path.to_s), timeout: 600
  )
  FixtureSupport.assert(corner_run.status.zero?, 'corner run changed status', corner_run.stderr)
  corner_ws = workspace_of.call(cache_base, corner_project)
  FixtureSupport.assert(populated(corner_ws / 'goose_home/core/debug'),
                        'unprepared coverage build missed the plain partition')
  FixtureSupport.assert(!populated(corner_ws / 'goose_home/core/debug-coverage'),
                        'unprepared coverage build used the coverage partition')

  # Structural cost guarantees: a compiler shim counts builds, each target prints an
  # execution marker, and provider shims fail loudly if the disabled path invokes one.
  build_log = root / 'build-calls.log'
  provider_log = root / 'provider-calls.log'
  compiler_shim = root / 'counting-goose'
  compiler_shim.write_text(<<~'RUBY')
    #!/usr/bin/env ruby
    File.open(ENV.fetch('GT_BUILD_LOG'), 'a') do |file|
      file.puts(ARGV.join(' ') + ' env=' + ENV['GOOSETEST_COVERAGE_CC'].to_s)
    end
    exec ENV.fetch('GT_REAL_GOOSE'), *ARGV
  RUBY
  compiler_shim.chmod(0o755)
  provider_bin = root / 'provider-shims'
  provider_bin.mkpath
  %w[llvm-profdata llvm-cov gcov].each do |name|
    shim = provider_bin / name
    shim.write_text(<<~RUBY)
      #!/usr/bin/env ruby
      File.open(#{provider_log.to_s.inspect}, 'a') { |file| file.puts(#{name.inspect} + ' ' + ARGV.join(' ')) }
      exit 2
    RUBY
    shim.chmod(0o755)
  end
  counting = materialize.call('counting-project')
  %w[core extra].each do |target|
    (counting / "test/#{target}/#{target}_test.goose").write_text(<<~GOOSE)
      namespace #{target}_only_test;

      import goosetest;
      import os;
      import src.shared;

      fn test_shared(t: goosetest::Test&) {
          t.assert_true(!file_exists("coverage/goose.json"));
          print("EXEC_MARK");
          t.assert_eq(7, shared::used());
      }
    GOOSE
  end
  counting_env = coverage_env.merge('GT_BUILD_LOG' => build_log.to_s,
                                    'GT_REAL_GOOSE' => goose.to_s)
  counted = FixtureSupport.run_capture(
    [cli, 'test', '--project', counting, '--compiler', compiler_shim.to_s],
    chdir: root, env: counting_env, timeout: 600
  )
  FixtureSupport.assert(counted.status.zero?, 'counting coverage run failed',
                        [counted.stdout, counted.stderr])
  builds = File.readlines(build_log).select { |line| line.start_with?('build ') }
  FixtureSupport.assert_equal(2, builds.length, 'coverage built more than once per target')
  builds.each do |line|
    FixtureSupport.assert_includes(line, '--cc', 'coverage build omitted --cc')
    FixtureSupport.assert(line.end_with?(" env=1\n"), "coverage build missed the wrapper env: #{line}")
  end
  FixtureSupport.assert_equal(2, counted.stdout.scan('EXEC_MARK').length,
                              'coverage executed a target more than once')
  counted_report = FixtureSupport.json_load(counting / 'coverage/goose.json')
  FixtureSupport.assert_equal(%w[core extra],
                              counted_report['targets'].map { |entry| entry['name'] },
                              'counting report targets')
  FixtureSupport.assert_equal(%w[complete complete],
                              counted_report['targets'].map { |entry| entry['status'] },
                              'counting report target statuses')
  FixtureSupport.assert_equal(2, counted_report['summary']['functions'],
                              'counting report denominator')
  counting_ws = workspace_of.call(cache_base, counting)
  FixtureSupport.assert(populated(counting_ws / 'goose_home/core/debug-coverage'),
                        'coverage cache partition missing')
  FixtureSupport.assert(!populated(counting_ws / 'goose_home/core/debug'),
                        'coverage reused the plain cache partition')

  plain = materialize.call('plain-project')
  plain_log = root / 'plain-build.log'
  plain_env = coverage_env.merge(
    'GT_BUILD_LOG' => plain_log.to_s, 'GT_REAL_GOOSE' => goose.to_s,
    'PATH' => "#{provider_bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH')}"
  )
  plain_run = FixtureSupport.run_capture(
    [cli, 'test', '--project', plain, '--compiler', compiler_shim.to_s, '--no-coverage'],
    chdir: root, env: plain_env, timeout: 600
  )
  FixtureSupport.assert(plain_run.status.zero?, 'plain counting run failed',
                        [plain_run.stdout, plain_run.stderr])
  plain_builds = File.readlines(plain_log).select { |line| line.start_with?('build ') }
  FixtureSupport.assert_equal(2, plain_builds.length, '--no-coverage built more than once per target')
  plain_builds.each do |line|
    FixtureSupport.assert(!line.include?('--cc'), "--no-coverage passed --cc: #{line}")
    FixtureSupport.assert(line.end_with?(" env=\n"), "--no-coverage set the wrapper env: #{line}")
  end
  FixtureSupport.assert(!provider_log.exist? || File.zero?(provider_log),
                        '--no-coverage invoked a provider tool')
  plain_ws = workspace_of.call(cache_base, plain)
  FixtureSupport.assert(!(plain_ws / 'coverage').exist?,
                        '--no-coverage wrote coverage artifacts')
  FixtureSupport.assert(!(plain / 'coverage').exist?, '--no-coverage wrote a report')
  FixtureSupport.assert(populated(plain_ws / 'goose_home/core/debug'),
                        '--no-coverage cache partition missing')
  FixtureSupport.assert(!populated(plain_ws / 'goose_home/core/debug-coverage'),
                        '--no-coverage used the instrumented cache partition')
end

puts 'compiler wrapper, flush shim, and default coverage verification passed'
