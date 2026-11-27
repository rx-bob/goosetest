# frozen_string_literal: true

# Compiler wrapper mode forwards probes, instruments stages, logs sources, and links the flush shim.
require_relative '../../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
goose = FixtureSupport.which('goose')
real_cc = FixtureSupport.which('clang')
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
  log = root / 'compile.log'
  shim = root / 'exit.c'
  fake = root / 'fake-cc'
  fake.write_text(<<~'RUBY')
    #!/usr/bin/env ruby
    require 'json'
    File.open(ENV.fetch('GT_FAKE_CAPTURE'), 'a') { |file| file.puts(JSON.generate(ARGV)) }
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
    'GT_FAKE_CAPTURE' => capture.to_s
  )

  capture.write_text('')
  probe = FixtureSupport.run_capture([cli, '--version'], chdir: root, env: base_env, timeout: 30)
  FixtureSupport.assert(probe.status.zero?, 'probe failed', probe.stderr)
  FixtureSupport.assert_includes(probe.stdout, 'fake clang version 1.0')
  FixtureSupport.assert_equal([['--version']], recorded(capture), 'probe was instrumented')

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
end

puts 'compiler wrapper and flush shim verification passed'
