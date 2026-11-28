# frozen_string_literal: true

# GNU gcov coverage verification: bounded .gcda/.gcno pairing, gcov JSON export, mapped hits,
# per-profile accuracy, malformed/old gcov fallback, and clean non-strict status.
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

# Placement is what the runtime writes; pairing copies are gcov's own working set.
def profile_gcda(workspace)
  workspace.rglob('**/profiles/*.gcda').map(&:to_s).sort
end

def assert_under(paths, directory, message)
  prefix = "#{directory}/"
  outside = paths.reject { |path| path.start_with?(prefix) }
  FixtureSupport.assert(outside.empty?, message, outside)
end

def assert_no_exports(directory, message)
  return unless directory.directory?

  names = directory.children.map { |path| path.basename.to_s }
  leftovers = names.select { |name| name.end_with?('.json') || name.end_with?('.gz') }
  FixtureSupport.assert(leftovers.empty?, message, leftovers)
end

def assert_pairs(directory, gcda_count)
  FixtureSupport.assert(directory.directory?, 'gcov pairing directory is missing')
  names = directory.children.map { |path| path.basename.to_s }.sort
  copies = names.select { |name| name.end_with?('.gcda') }
  objects = names.select { |name| name.end_with?('.gcno') }
  FixtureSupport.assert_equal(gcda_count, copies.length, 'gcov pairing copy count')
  FixtureSupport.assert_equal(copies.length, objects.length, 'gcov pairing object count')
  FixtureSupport.assert(copies.map { |name| name.sub('.gcda', '') } ==
                        objects.map { |name| name.sub('.gcno', '') },
                        'gcov pairing copies do not share a base name')
  FixtureSupport.assert(names.none? { |name| name.end_with?('.json') },
                        'gcov export JSON was left behind', names)
  FixtureSupport.assert(names.none? { |name| name.end_with?('.gz') },
                        'gcov compressed export was left behind', names)
  directory.children.each do |path|
    FixtureSupport.assert(path.size.positive?, 'empty gcov pairing copy', path.to_s)
  end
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
  (project / 'main.goose').write_text(
    "import goosetest from \"#{FixtureSupport.repo}\";\n"
  )
  workspace_base = root / 'workspace'
  env = FixtureSupport.environment('GOOSE_HOME' => (root / 'cache').to_s,
                                   'GOOSE_CC' => compiler.to_s,
                                   'GOOSETEST_CACHE' => workspace_base.to_s,
                                   'GOOSETEST_RUNTIME' => FixtureSupport.repo.to_s)
  env['SDKROOT'] = sdk unless sdk.nil?

  workspace = workspace_base / Digest::SHA256.hexdigest(project.realpath.to_s)
  target_root = workspace / 'coverage/default'
  debug_profiles = target_root / 'debug/profiles'
  debug_pairs = target_root / 'debug/gcov-pairs'
  debug = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                     chdir: root, env: env, timeout: 300)
  FixtureSupport.assert_equal(0, debug.status,
                              "gcov debug run status #{[debug.stdout, debug.stderr].inspect}")
  summary = /Coverage: (\d+)\/(\d+) functions \((\d+\.\d\d)%\) -> coverage\/goose\.json/
            .match(debug.stdout)
  FixtureSupport.assert(!summary.nil?, 'gcov summary format', debug.stdout)
  FixtureSupport.assert_includes(debug.stdout, 'Cases: 1 passed, 0 failed'.b, 'gcov debug cases')
  FixtureSupport.assert(!debug.stderr.include?('WARNING: coverage'.b),
                        'gcov debug run warned', debug.stderr)

  report = FixtureSupport.json_load(project / 'coverage/goose.json')
  FixtureSupport.assert_equal(1, report['schema_version'], 'coverage schema')
  FixtureSupport.assert_equal(false, report['incomplete'], 'gcov debug report completeness')
  FixtureSupport.assert_equal('exact', report['accuracy'], 'gcov debug report accuracy')
  FixtureSupport.assert(report['summary']['covered'].positive?, 'gcov debug covered count')
  FixtureSupport.assert(report['summary']['functions'] >= 2, 'gcov debug function count')
  FixtureSupport.assert_equal(report['summary']['covered'], summary[1].to_i,
                              'gcov summary covered count')
  FixtureSupport.assert_equal(report['summary']['functions'], summary[2].to_i,
                              'gcov summary function count')
  target = report['targets'].find { |entry| entry['name'] == 'default' }
  FixtureSupport.assert(!target.nil?, 'default target missing')
  FixtureSupport.assert_equal('gcov', target['backend'], 'debug target backend')
  FixtureSupport.assert_equal('exact', target['accuracy'], 'debug accuracy')
  FixtureSupport.assert_equal('complete', target['status'], 'debug target status')
  FixtureSupport.assert_equal('', target['error'], 'debug target error')

  paths = report['files'].map { |entry| entry['path'] }
  FixtureSupport.assert_includes(paths, 'src/sample.goose', 'compiled file missing')
  FixtureSupport.assert(paths.none? { |path| path.start_with?('/') },
                        'system header entered the report', paths)
  FixtureSupport.assert(paths.none? { |path| path.include?('/include/') },
                        'system header entered the report', paths)
  sample = report['files'].find { |entry| entry['path'] == 'src/sample.goose' }
  called = sample['functions'].find { |entry| entry['qualified_name'] == 'sample::called' }
  uncalled = sample['functions'].find { |entry| entry['qualified_name'] == 'sample::uncalled' }
  FixtureSupport.assert(!called.nil?, 'called function missing', sample)
  FixtureSupport.assert(called['hits'].positive?, 'called function was not covered', called)
  FixtureSupport.assert_equal(2, called['line'], 'called function declaration line')
  FixtureSupport.assert(!uncalled.nil?, 'uncalled function missing', sample)
  FixtureSupport.assert_equal(0, uncalled['hits'], 'uncalled function hits')
  FixtureSupport.assert_equal(6, uncalled['line'], 'uncalled function declaration line')
  FixtureSupport.assert_equal(false, uncalled['covered'], 'uncalled covered flag')

  debug_gcda = profile_gcda(workspace)
  FixtureSupport.assert(!debug_gcda.empty?, '.gcda files were not produced')
  assert_under(debug_gcda, debug_profiles, '.gcda outside the per-target directory')
  FixtureSupport.assert(debug_gcda.all? { |path| File.dirname(path) == debug_profiles.to_s },
                        '.gcda were not placed flat in the per-target directory', debug_gcda)
  FixtureSupport.assert(debug_gcda.all? { |path| (File.size(path)).positive? },
                        'empty .gcda file', debug_gcda)
  assert_pairs(debug_pairs, debug_gcda.length)
  [project / 'src', project / 'test'].each do |directory|
    FixtureSupport.assert(directory.rglob('**/*.gcda').empty?,
                          '.gcda in project source', directory.to_s)
    FixtureSupport.assert(directory.rglob('**/*.gcno').empty?,
                          '.gcno in project source', directory.to_s)
  end
  log_path = target_root / 'debug/compiled-c.txt'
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
  stale_pair = debug_pairs / 'stale.json'
  stale_pair.write_text('stale')
  rerun = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                     chdir: root, env: env, timeout: 300)
  FixtureSupport.assert_equal(0, rerun.status,
                              "gcov rerun status #{[rerun.stdout, rerun.stderr].inspect}")
  FixtureSupport.assert(!stale.file?, 'stale .gcda survived the pre-run clean')
  FixtureSupport.assert(keep.file?, 'pre-run clean removed an unrelated file')
  FixtureSupport.assert(!stale_pair.file?, 'stale gcov pairing file survived the pre-run clean')
  FixtureSupport.assert_equal(debug_gcda, profile_gcda(workspace),
                              'gcda set changed across an identical rerun')
  assert_pairs(debug_pairs, debug_gcda.length)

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
  FixtureSupport.assert_equal(debug_gcda, profile_gcda(workspace),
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
  FixtureSupport.assert_equal('complete', optimized_target['status'], 'optimized target status')
  FixtureSupport.assert_equal(false, optimized_report['incomplete'],
                              'optimized report completeness')
  FixtureSupport.assert_equal('approximate', optimized_report['accuracy'],
                              'optimized report accuracy')
  optimized_profiles = target_root / 'optimized/profiles'
  optimized_gcda = optimized_profiles.children.select { |path| path.extname == '.gcda' }
                                 .map(&:to_s).sort
  FixtureSupport.assert(!optimized_gcda.empty?, 'optimized .gcda files were not produced')
  assert_under(optimized_gcda, optimized_profiles, 'optimized .gcda outside the target directory')
  FixtureSupport.assert_equal(debug_gcda, profile_gcda(workspace) - optimized_gcda,
                              'optimized run disturbed the debug .gcda set')
  assert_pairs(target_root / 'optimized/gcov-pairs', optimized_gcda.length)
  # gcc -O2 inlines or eliminates the fixture functions, so the optimized gcov export may drop
  # src/sample.goose entirely; when it survives, only the reachable function may be reported.
  optimized_paths = optimized_report['files'].map { |entry| entry['path'] }
  FixtureSupport.assert(optimized_paths.none? { |path| path.start_with?('/') },
                        'system header entered the optimized report', optimized_paths)
  FixtureSupport.assert_equal('', optimized_target['error'], 'optimized target error')
  if optimized_paths.include?('src/sample.goose')
    optimized_sample = optimized_report['files'].find do |entry|
      entry['path'] == 'src/sample.goose'
    end
    optimized_names = optimized_sample['functions'].map { |entry| entry['qualified_name'] }
    FixtureSupport.assert(!optimized_names.include?('sample::uncalled'),
                          'optimized run reported an eliminated function', optimized_names)
  end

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
  non_gnu_gcov = path_text.downcase.include?('llvm') || path_text.downcase.include?('clang')
  wrapped = FixtureSupport.environment('GOOSE_HOME' => (root / 'wrapped-cache').to_s,
                                       'GOOSE_CC' => wrapper.to_s,
                                       'GT_REAL_CC' => compiler.to_s,
                                       'GT_ENV_LOG' => env_log.to_s,
                                       'GOOSETEST_CACHE' => workspace_base.to_s,
                                       'GOOSETEST_RUNTIME' => FixtureSupport.repo.to_s)
  wrapped['SDKROOT'] = sdk unless sdk.nil?
  non_strict = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                          chdir: root, env: wrapped, timeout: 300)
  FixtureSupport.assert_equal(0, non_strict.status,
                              "wrapped compiler non-strict status #{[non_strict.stdout, non_strict.stderr].inspect}")
  assert_no_exports(debug_pairs, 'compiler switch left a stale gcov export')
  if non_gnu_gcov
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

  # An old or malformed gcov export must warn once, keep non-strict status, and stay strict-clean.
  bad_bin = root / 'bad-bin'
  bad_bin.mkdir
  bad_compiler = bad_bin / 'gcc-16'
  bad_compiler.write_text("#!/bin/sh\nexec \"$GT_REAL_CC\" \"$@\"\n")
  bad_compiler.chmod(0o755)
  bad_gcov = bad_bin / 'gcov-16'
  bad_gcov.write_text(<<~'SH')
    #!/bin/sh
    case "$1" in
      --version|-v) printf 'gcov (GNU gcc) 8.5.0\nJSON format version: 2\n'; exit 0 ;;
    esac
    printf '{"format_version": "1", "files": []}\n'
    exit 0
  SH
  bad_gcov.chmod(0o755)
  bad_env = FixtureSupport.environment('GOOSE_HOME' => (root / 'bad-cache').to_s,
                                       'GOOSE_CC' => bad_compiler.to_s,
                                       'GT_REAL_CC' => compiler.to_s,
                                       'GOOSETEST_CACHE' => workspace_base.to_s,
                                       'GOOSETEST_RUNTIME' => FixtureSupport.repo.to_s)
  bad_env['SDKROOT'] = sdk unless sdk.nil?
  old_format = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                          chdir: root, env: bad_env, timeout: 300)
  FixtureSupport.assert_equal(0, old_format.status,
                              "old gcov non-strict status #{[old_format.stdout, old_format.stderr].inspect}")
  FixtureSupport.assert_includes(old_format.stderr,
                                 'WARNING: coverage default: gcov JSON format is unsupported'.b,
                                 'old gcov format warning')
  FixtureSupport.assert_equal(1, old_format.stderr.scan('WARNING: coverage default:'.b).length,
                              'old gcov format warned more than once')
  assert_no_exports(debug_pairs, 'old gcov export left JSON behind')
  failed_report = FixtureSupport.json_load(project / 'coverage/goose.json')
  FixtureSupport.assert_equal(true, failed_report['incomplete'],
                              'old gcov report completeness')
  failed_target = failed_report['targets'].find { |entry| entry['name'] == 'default' }
  FixtureSupport.assert_equal('gcov', failed_target['backend'], 'old gcov backend')
  FixtureSupport.assert_equal('failed', failed_target['status'], 'old gcov target status')
  FixtureSupport.assert_equal('gcov JSON format is unsupported', failed_target['error'],
                              'old gcov target error')
  FixtureSupport.assert_equal(0, failed_report['summary']['functions'],
                              'old gcov published partial functions')
  strict_old = FixtureSupport.run_capture(
    [cli, 'test', '--project', project, '--coverage-strict'],
    chdir: root, env: bad_env, timeout: 300
  )
  FixtureSupport.assert_equal(2, strict_old.status, 'old gcov strict status')
  assert_no_exports(debug_pairs, 'strict old gcov export left JSON behind')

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
                                          'GT_REAL_CC' => compiler.to_s,
                                          'GOOSETEST_CACHE' => workspace_base.to_s,
                                          'GOOSETEST_RUNTIME' => FixtureSupport.repo.to_s)
  cancel_env['SDKROOT'] = sdk unless sdk.nil?
  cancelled = FixtureSupport.run_capture([cli, 'test', '--project', project],
                                         chdir: root, env: cancel_env, timeout: 300)
  FixtureSupport.assert_equal(130, cancelled.status,
                              "gcov probe cancellation status #{[cancelled.stdout, cancelled.stderr].inspect}")
  FixtureSupport.assert_includes(cancelled.stderr,
                                 'coverage probe for target default was cancelled'.b,
                                 'gcov probe cancellation message')
  assert_no_exports(debug_pairs, 'cancelled gcov probe left JSON behind')
end

puts 'gcov pairing, JSON export, mapped hits, and accuracy verification passed'
