# frozen_string_literal: true

# GNU gcov instrumentation writes .gcda only under the per-target profile directory,
# flushes through Goose's _Exit, labels accuracy per profile, cleans stale profiles,
# and never hands GCOV_PREFIX to the compiler child.
require_relative '../../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
goose = FixtureSupport.which('goose')
fixture = Pathname.new(__dir__)
FixtureSupport.assert(!goose.nil?, 'goose is required')

def version_text(path)
  result = FixtureSupport.run_capture([path, '--version'], timeout: 30)
  return nil unless result.status.zero?

  result.stdout.force_encoding('UTF-8').scrub
end

def gnu_gcc
  candidates = [ENV['GOOSE_CC'], 'gcc', 'gcc-16', 'gcc-15', 'gcc-14', 'gcc-13', 'gcc-12']
  candidates.compact.each do |name|
    path = name.include?('/') ? name : FixtureSupport.which(name)
    next if path.nil? || !File.file?(path) || !File.executable?(path)

    text = version_text(path)
    next if text.nil?

    lowered = text.downcase
    next if lowered.include?('clang') || lowered.include?('llvm')
    next unless lowered.include?('gcc') || text.include?('Free Software Foundation')

    return Pathname.new(path)
  end
  nil
end

def sdk_root
  result = FixtureSupport.run_capture(['xcrun', '--show-sdk-path'], timeout: 30)
  return nil unless result.status.zero?

  path = result.stdout.force_encoding('UTF-8').strip
  path.empty? || !File.directory?(path) ? nil : path
rescue FixtureSupport::Failure, Errno::ENOENT
  nil
end

def gcda_files(project)
  project.rglob('**/*.gcda').map(&:to_s).sort
end

def assert_under(paths, directory, message)
  prefix = "#{directory}/"
  outside = paths.reject { |path| path.start_with?(prefix) }
  FixtureSupport.assert(outside.empty?, message, outside)
end

compiler = gnu_gcc
if compiler.nil?
  puts 'SKIP: gcov coverage verification needs a GNU gcc on this host (none found)'
  exit 0
end

sdk = sdk_root

Dir.mktmpdir('goosetest-coverage-gcc-') do |temporary|
  root = Pathname.new(temporary).realpath
  project = root / 'project'
  FixtureSupport.materialize_templates(fixture / 'project', project)
  (root / 'goosetest').symlink_to(FixtureSupport.repo)
  env = FixtureSupport.environment('GOOSE_HOME' => (root / 'cache').to_s,
                                   'GOOSE_CC' => compiler.to_s)
  env['SDKROOT'] = sdk unless sdk.nil?

  debug_profiles = project / 'goosetest_generated/coverage/default/debug/profiles'
  debug = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                     chdir: root, env: env, timeout: 300)
  FixtureSupport.assert_equal(0, debug.status,
                              "gcov debug run status #{[debug.stdout, debug.stderr].inspect}")
  FixtureSupport.assert_includes(debug.stdout, 'Coverage: '.b, 'coverage summary')
  FixtureSupport.assert_includes(debug.stdout, 'Cases: 1 passed, 0 failed'.b, 'gcov debug cases')
  FixtureSupport.assert_includes(
    debug.stderr,
    'WARNING: coverage default: gcov collection is not implemented'.b,
    'gcov collection is still an explicit provider error'
  )

  report = FixtureSupport.json_load(project / 'coverage/goose.json')
  FixtureSupport.assert_equal(1, report['schema_version'], 'coverage schema')
  target = report['targets'].find { |entry| entry['name'] == 'default' }
  FixtureSupport.assert(!target.nil?, 'default target missing')
  FixtureSupport.assert_equal('gcov', target['backend'], 'debug target backend')
  FixtureSupport.assert_equal('exact', target['accuracy'], 'debug accuracy')
  FixtureSupport.assert_equal('failed', target['status'], 'debug target status')
  FixtureSupport.assert_equal('gcov collection is not implemented', target['error'],
                              'debug target error')
  FixtureSupport.assert_equal(true, report['incomplete'], 'debug report completeness')

  debug_gcda = gcda_files(project)
  FixtureSupport.assert(!debug_gcda.empty?, '.gcda files were not produced')
  assert_under(debug_gcda, debug_profiles, '.gcda outside the per-target directory')
  names = debug_gcda.map { |path| File.basename(path) }
  FixtureSupport.assert(names.any? { |name| name.start_with?('tests-') },
                        'generated target .gcda missing', names)
  FixtureSupport.assert(debug_gcda.all? { |path| File.dirname(path) == debug_profiles.to_s },
                        '.gcda were not placed flat in the per-target directory',
                        debug_gcda)
  FixtureSupport.assert(debug_gcda.all? { |path| (File.size(path)).positive? },
                        'empty .gcda file', debug_gcda)
  [project / 'src', project / 'test'].each do |directory|
    FixtureSupport.assert(directory.rglob('**/*.gcda').empty?,
                          '.gcda in project source', directory.to_s)
  end
  log_path = project / 'goosetest_generated/coverage/default/debug/compile.log'
  FixtureSupport.assert(log_path.file?, 'compile log is missing')
  log_lines = log_path.read_text.lines.map(&:chomp).reject(&:empty?)
  FixtureSupport.assert(!log_lines.empty?, 'compile log is empty')
  FixtureSupport.assert(log_lines.size <= 4096, 'compile log is unbounded', log_lines.size)
  FixtureSupport.assert(log_lines.all? { |line| line.start_with?('/') && line.end_with?('.c') },
                        'compile log recorded a non-absolute or non-C argument', log_lines)
  FixtureSupport.assert(log_lines.any? { |line| line.include?('/build/prog/') },
                        'compile log missed the generated program source', log_lines)
  FixtureSupport.assert(log_lines.any? { |line| line.include?('/build/runtime/') },
                        'compile log missed the runtime source', log_lines)
  FixtureSupport.assert(log_lines.none? { |line| line.include?('//') },
                        'compile log recorded a doubled path', log_lines)

  stale = debug_profiles / 'stale.gcda'
  stale.write_text('not a gcov profile')
  keep = debug_profiles / 'keep.txt'
  keep.write_text('keep')
  rerun = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                     chdir: root, env: env, timeout: 300)
  FixtureSupport.assert_equal(0, rerun.status,
                              "gcov rerun status #{[rerun.stdout, rerun.stderr].inspect}")
  FixtureSupport.assert(!stale.file?, 'stale .gcda survived the pre-run clean')
  FixtureSupport.assert(keep.file?, 'pre-run clean removed an unrelated file')
  FixtureSupport.assert_equal(debug_gcda, gcda_files(project),
                              'gcda set changed across an identical rerun')

  relative = FixtureSupport.run_capture([cli, 'test', '--project', 'project'],
                                        chdir: root, env: env, timeout: 300)
  FixtureSupport.assert_equal(0, relative.status,
                              "gcov relative project status #{[relative.stdout, relative.stderr].inspect}")
  FixtureSupport.assert_includes(relative.stdout, 'Cases: 1 passed, 0 failed'.b,
                                 'relative project cases')
  FixtureSupport.assert(!(root / 'project' / 'project').exist?,
                        'relative --project doubled the project path')
  FixtureSupport.assert(!(project / 'project').exist?,
                        'relative --project created a nested project copy')
  FixtureSupport.assert_equal(debug_gcda, gcda_files(project),
                              'relative --project moved the .gcda files')
  FixtureSupport.assert(debug_gcda.all? { |path| File.dirname(path) == debug_profiles.to_s },
                        'relative --project broke flat placement', debug_gcda)

  optimized = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--profile', 'optimized'],
    chdir: root, env: env, timeout: 300
  )
  FixtureSupport.assert_equal(0, optimized.status,
                              "gcov optimized run status #{[optimized.stdout, optimized.stderr].inspect}")
  optimized_report = FixtureSupport.json_load(project / 'coverage/goose.json')
  optimized_target = optimized_report['targets'].find { |entry| entry['name'] == 'default' }
  FixtureSupport.assert(!optimized_target.nil?, 'optimized target missing')
  FixtureSupport.assert_equal('gcov', optimized_target['backend'], 'optimized backend')
  FixtureSupport.assert_equal('approximate', optimized_target['accuracy'], 'optimized accuracy')
  optimized_profiles = project / 'goosetest_generated/coverage/default/optimized/profiles'
  optimized_gcda = gcda_files(project).select { |path| path.include?('/optimized/') }
  FixtureSupport.assert(!optimized_gcda.empty?, 'optimized .gcda files were not produced')
  assert_under(optimized_gcda, optimized_profiles, 'optimized .gcda outside the target directory')
  FixtureSupport.assert_equal(debug_gcda, gcda_files(project) - optimized_gcda,
                              'optimized run disturbed the debug .gcda set')

  # A gcc-named wrapper without a sibling gcov exercises PATH discovery and records
  # whether the compiler child ever saw GCOV_PREFIX.
  bin = root / 'bin'
  bin.mkdir
  env_log = root / 'compiler-env.log'
  env_log.write_text('')
  wrapper = bin / 'gcc-16'
  wrapper.write_text(<<~'SH')
    #!/bin/sh
    case "$1" in
      --version|-v|-dumpversion|-dumpmachine|--help) exec "$GT_REAL_CC" "$@" ;;
    esac
    if [ -n "$GT_ENV_LOG" ]; then
      printf 'invoked\n' >> "$GT_ENV_LOG"
      env | grep -q '^GCOV_PREFIX' && printf 'GCOV_PREFIX\n' >> "$GT_ENV_LOG"
    fi
    exec "$GT_REAL_CC" "$@"
  SH
  wrapper.chmod(0o755)
  path_gcov = FixtureSupport.which('gcov')
  path_text = path_gcov.nil? ? '' : version_text(path_gcov).to_s
  apple_gcov = path_text.downcase.include?('llvm') || path_text.downcase.include?('clang')
  wrapped = FixtureSupport.environment('GOOSE_HOME' => (root / 'wrapped-cache').to_s,
                                       'GOOSE_CC' => wrapper.to_s,
                                       'GT_REAL_CC' => compiler.to_s,
                                       'GT_ENV_LOG' => env_log.to_s)
  wrapped['SDKROOT'] = sdk unless sdk.nil?
  non_strict = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                          chdir: root, env: wrapped, timeout: 300)
  FixtureSupport.assert_equal(0, non_strict.status,
                              "wrapped compiler non-strict status #{[non_strict.stdout, non_strict.stderr].inspect}")
  if apple_gcov
    FixtureSupport.assert_includes(non_strict.stderr, 'gcov is not GNU gcov'.b,
                                   'non-GNU gcov warning')
    strict = FixtureSupport.run_capture(
      [cli, 'test', '--project', project, '--coverage-strict'],
      chdir: root, env: wrapped, timeout: 300
    )
    FixtureSupport.assert_equal(2, strict.status, 'non-GNU gcov strict status')
    FixtureSupport.assert_includes(strict.stderr, 'gcov is not GNU gcov'.b,
                                   'non-GNU gcov strict warning')
  end
  observations = env_log.read_text.lines.map(&:chomp)
  FixtureSupport.assert(!observations.empty?, 'compiler wrapper was never invoked')
  FixtureSupport.assert(!observations.include?('GCOV_PREFIX'),
                        'compiler child received GCOV_PREFIX', observations)

  cancel_bin = root / 'cancel-bin'
  cancel_bin.mkdir
  passthrough = cancel_bin / 'gcc-16'
  passthrough.write_text("#!/bin/sh\nexec \"$GT_REAL_CC\" \"$@\"\n")
  passthrough.chmod(0o755)
  cancelling = cancel_bin / 'gcov-16'
  cancelling.write_text("#!/bin/sh\nkill -INT $PPID\nsleep 30\n")
  cancelling.chmod(0o755)
  cancel_env = FixtureSupport.environment('GOOSE_HOME' => (root / 'cancel-cache').to_s,
                                          'GOOSE_CC' => passthrough.to_s,
                                          'GT_REAL_CC' => compiler.to_s)
  cancel_env['SDKROOT'] = sdk unless sdk.nil?
  cancelled = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                         chdir: root, env: cancel_env, timeout: 300)
  FixtureSupport.assert_equal(130, cancelled.status,
                              "gcov probe cancellation status #{[cancelled.stdout, cancelled.stderr].inspect}")
  FixtureSupport.assert_includes(cancelled.stderr,
                                 'coverage probe for target default was cancelled'.b,
                                 'gcov probe cancellation message')
end

puts 'gcov instrumentation, placement, cleanup, and accuracy verification passed'
