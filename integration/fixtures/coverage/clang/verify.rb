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

Dir.mktmpdir('goosetest-coverage-wrapper-') do |temporary|
  root = Pathname.new(temporary).realpath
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
  (project / 'goosetest_root.goose').write_text(
    "import goosetest from \"../goosetest\";\n" \
    "import goosetest_generated.runner;\n" \
    "fn main() { exit(goosetest_generated::run_all()); }\n"
  )
  (project / 'src/sample.goose').write_text(
    "namespace sample;\nfn called() -> i64 { return 7; }\n" \
    "fn uncalled() -> i64 { return 9; }\n"
  )
  (project / 'test/sample_test.goose').write_text(
    "namespace sample_test;\nimport goosetest;\nimport src.sample;\n" \
    "fn test_called(t: goosetest::Test&) { t.assert_eq(7, sample::called()); }\n"
  )
  coverage_env = FixtureSupport.environment('GOOSE_HOME' => (root / 'coverage-cache').to_s)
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
  multi_project = root / 'multi-project'
  multi_fixture.rglob('**/*.goose.data').each do |template|
    path = multi_project / template.relative_path_from(multi_fixture)
    path = path.with_suffix('')
    path.parent.mkdir(parents: true)
    FixtureSupport.copy_file(template, path)
  end
  FixtureSupport.copy_file(multi_fixture / 'goosetest.json', multi_project / 'goosetest.json')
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
  FixtureSupport.assert_equal(6, union_report['summary']['functions'], 'union denominator')
  FixtureSupport.assert_equal(3, union_report['summary']['covered'], 'union covered functions')
  FixtureSupport.assert(union_report['warnings'].empty?, 'union reported ambiguous functions',
                        union_report['warnings'])
  union = union_report['files'].to_h do |file|
    [file['path'], file['functions'].to_h { |entry| [entry['qualified_name'], entry['hits']] }]
  end
  FixtureSupport.assert_equal(1, union.fetch('core.goose').fetch('main'), 'core entry main')
  FixtureSupport.assert_equal(1, union.fetch('extra.goose').fetch('main'), 'extra entry main')
  FixtureSupport.assert_equal(2, union.fetch('src/shared.goose').fetch('shared::used'),
                              'shared hits summed')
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
  FixtureSupport.assert_equal(['core.goose', 'src/shared.goose'],
                              selected_report['files'].map { |entry| entry['path'] },
                              'unselected target contributed files')
end

puts 'compiler wrapper, flush shim, and default coverage verification passed'
