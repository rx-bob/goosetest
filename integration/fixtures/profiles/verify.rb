# frozen_string_literal: true

# Independent profile argv, child-environment, and native-cache oracle.

require_relative '../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
repo = Pathname.new(__dir__).parent.parent.parent
real_goose = which('goose') or raise FixtureSupport::Failure, 'goose not found'
CALLER_HOME = '/caller Goose cache ;$(literal)'
RUNNER = '.goosetest_runner.goose'

def run_fixture(cli, args, cwd, env, status = 0)
  args = [*args, '--no-coverage'] if args.first == 'test'
  result = run_capture([cli, *args], chdir: cwd, env: env, timeout: 240)
  assert(result.status == status, 'unexpected status',
         [args, result.status, result.stdout, result.stderr])
  result
end

# Zero-root projects: the native sidecar is mirrored from main.build for a legacy layout and
# named explicitly for a configured target.
def make_project(path, package_link, configured = false)
  test_root = configured ? 'tests' : 'test'
  path.mkdir(parents: true)
  (path / 'src').mkdir
  (path / test_root).mkdir
  (path / 'native').mkdir
  (path / 'native/profile.c').write_text(
    "#include <stdlib.h>\n#include <string.h>\n" \
    "int gt_profile_mode(void) {\n#ifdef __OPTIMIZE__\nreturn 1;\n#else\nreturn 0;\n#endif\n}\n" \
    "int gt_parent_home_matches(void) { const char *v = getenv(\"GOOSE_HOME\"); " \
    "return v && !strcmp(v, #{JSON.generate(CALLER_HOME)}); }\n" \
    "int gt_parent_home_empty(void) { const char *v = getenv(\"GOOSE_HOME\"); return !v || !*v; }\n"
  )
  (path / 'src/value.goose').write_text(
    "namespace value;\nfn answer() -> i64 { return 42; }\n"
  )
  if configured
    (path / 'goosetest.json').write_text(json_dump(
      'version' => 1,
      'packages' => { 'goosetest' => package_link },
      'targets' => [{ 'name' => 'core', 'build' => 'goosetest_core.build',
                      'tests' => [{ 'path' => test_root, 'kind' => 'unit' }] }]
    ))
    (path / 'goosetest_core.build').write_text('c_sources = ["native/profile.c"];' + "\n")
  else
    (path / 'main.goose').write_text("import goosetest from \"#{package_link}\";\n")
    (path / 'main.build').write_text('c_sources = ["native/profile.c"];' + "\n")
  end
  test_root
end

def write_case(project, test_root, expected_mode, empty_home = false)
  home_assertion = if empty_home
                     't.assert_true(gt_parent_home_empty());'
                   else
                     't.assert_true(gt_parent_home_matches());'
                   end
  (project / test_root / 'value_test.goose').write_text(
    "namespace value_test;\nimport goosetest;\nimport src.value;\n" \
    "extern \"gt_profile_mode\" fn profile_mode() -> i64;\n" \
    "extern \"gt_parent_home_matches\" fn gt_parent_home_matches() -> bool;\n" \
    "extern \"gt_parent_home_empty\" fn gt_parent_home_empty() -> bool;\n" \
    "fn test_profile(t: goosetest::Test&) {\n" \
    "    t.assert_eq(#{expected_mode}, profile_mode());\n" \
    "    #{home_assertion}\n" \
    "    t.assert_eq(42, value::answer());\n}\n"
  )
end

def write_recovery_cases(project, expected_mode)
  (project / 'test/value_test.goose').write_text(<<~GOOSE)
    namespace value_test;
    import goosetest;
    import src.value;
    extern "gt_profile_mode" fn profile_mode() -> i64;
    extern "gt_parent_home_matches" fn gt_parent_home_matches() -> bool;
    struct Fixture { acquired: bool = false }
    var next_case: i64 = 0;
    var cleanup_count: i64 = 0;
    fn before_each(t: goosetest::Test&, f: Fixture&) {
        next_case += 1;
        if next_case == 1 { print("EVENT BEFORE A"); }
        else if next_case == 2 { print("EVENT BEFORE B"); }
        else if next_case == 3 { f.acquired = true; print("EVENT ACQUIRE C"); }
        else { print("EVENT BEFORE D"); }
    }
    fn after_each(t: goosetest::Test&, f: Fixture&) {
        if f.acquired { cleanup_count += 1; f.acquired = false; print("EVENT CLEANUP C"); }
        else if next_case == 1 { print("EVENT AFTER A"); }
        else if next_case == 2 { print("EVENT AFTER B"); }
        else { print("EVENT AFTER D"); }
    }
    fn test_case_a(t: goosetest::Test&, f: Fixture&) {
        t.assert_eq(4, 2 + 2);
        t.assert_eq(#{expected_mode}, profile_mode());
        t.assert_true(gt_parent_home_matches());
        t.assert_eq(42, value::answer());
    }
    fn test_case_b(t: goosetest::Test&, f: Fixture&) {
        t.check_eq(99, 4, "soft check failure");
        print("EVENT SOFT CONTINUES");
        t.assert_eq(5, 2 + 2, "case_b hard failure");
        print("NEVER CASE B");
    }
    fn test_case_c(t: goosetest::Test&, f: Fixture&) {
        print("EVENT BODY C");
        t.fail("case_c body failure");
        print("NEVER CASE C");
    }
    fn test_case_d(t: goosetest::Test&, f: Fixture&) {
        print("EVENT BODY D");
        t.assert_eq(1, cleanup_count);
    }
  GOOSE
  (project / 'test/disabled_test.goose').write_text(<<~GOOSE)
    namespace disabled_test;
    import goosetest;
    fn before_all() { print("NEVER DISABLED SUITE SETUP"); }
    fn after_all() { print("NEVER DISABLED SUITE CLEANUP"); }
    // @Disabled("profile disabled fixture")
    fn test_disabled(t: goosetest::Test&) { print("NEVER DISABLED BODY"); t.fail("disabled"); }
  GOOSE
end

# The per-project workspace key is sha256(realpath(project)) under the resolved cache base.
def workspace(base, project)
  base / Digest::SHA256.hexdigest(project.realpath.to_s)
end

def compiler_argv(project, base, target, optimize, debug, offline: false)
  argv = ['build', RUNNER, optimize]
  argv << debug unless debug.nil?
  argv << '--offline' if offline
  argv + ['-o', (workspace(base, project) / target / 'tests').to_s]
end

def compiler_record(log, label)
  value = JSON.parse(log.read_text)
  assert_equal(label, value['argv'], 'compiler argv')
  assert(!value['home'].nil?, 'missing compiler home', value)
  value
end

Dir.mktmpdir('goosetest-profile-') do |temporary|
  work = Pathname.new(temporary).realpath
  # The locator refuses symlinked package directories, so declare the checkout itself.
  project = work / 'consumer space ;$(literal)'
  test_root = make_project(project, repo.to_s)
  log = work / 'compiler.json'
  compiler = project / 'goose-profile-proxy'
  compiler.write_text(<<~RUBY)
    #!#{ruby_executable}
    require 'json'
    log = #{log.to_s.dump}
    File.write(log, JSON.generate({'argv' => ARGV, 'home' => ENV['GOOSE_HOME'], 'path' => ENV['PATH']}))
    exec(#{real_goose.dump}, *ARGV)
  RUBY
  compiler.chmod(0o700)
  default_cache = work / 'default cache ;$(literal)'
  env = environment('GOOSE_HOME' => CALLER_HOME, 'GOOSETEST_CACHE' => default_cache.to_s)
  absolute_cache = work / 'explicit cache ;$(literal)'
  write_case(project, test_root, 0)

  # Read-only discovery never creates the workspace cache.
  run_fixture(cli, ['list', '--project', project], work, env)
  assert(!workspace(default_cache, project).exist?)
  run_fixture(cli, ['check-mirror', '--project', project], work, env)
  assert(!workspace(default_cache, project).exist?)

  # The same sidecar source compiles under both profiles in distinct GOOSE_HOME partitions.
  [['debug', 0, '-O0', '--debug'], ['optimized', 1, '-O2', nil]].each do |profile, mode, optimize, debug|
    write_case(project, test_root, mode)
    run_fixture(cli, ['test', '--project', project, '--profile', profile, '--offline',
                      '--cache-root', absolute_cache, '--compiler', compiler], work, env)
    record = compiler_record(log,
                             compiler_argv(project, absolute_cache, 'default', optimize, debug,
                                           offline: true))
    home = workspace(absolute_cache, project) / 'goose_home/default' / profile
    assert_equal(home.to_s, record['home'], 'profile cache home')
    assert_equal(env['PATH'], record['path'], 'compiler PATH')
    assert(home.directory?)
    assert(!(home.to_s.include?'-coverage'), 'plain profile used a coverage partition')
  end

  # Without --cache-root the base comes from GOOSETEST_CACHE, never from the caller GOOSE_HOME.
  write_case(project, test_root, 0)
  run_fixture(cli, ['test', '--project', project, '--compiler', compiler], work, env)
  partition = workspace(default_cache, project) / 'goose_home/default/debug'
  record = compiler_record(log, compiler_argv(project, default_cache, 'default', '-O0', '--debug'))
  assert_equal(partition.to_s, record['home'], 'default cache home')
  assert(partition.directory?)
  run_fixture(cli, ['list', '--project', project], work, env)
  assert(partition.directory?)
  (partition / 'owned-by-compiler-cache').write_text('keep')
  write_case(project, test_root, 0)
  run_fixture(cli, ['test', '--project', project, '--compiler', compiler], work, env)
  record = compiler_record(log, compiler_argv(project, default_cache, 'default', '-O0', '--debug'))
  assert_equal(partition.to_s, record['home'])
  assert_equal('keep', (partition / 'owned-by-compiler-cache').read_text)

  # Without --cache-root or GOOSETEST_CACHE, XDG_CACHE_HOME/goosetest is next; HOME/.cache
  # is the final fallback.
  write_case(project, test_root, 0)
  xdg = work / 'xdg ;$(literal)'
  xdg_env = env.merge('XDG_CACHE_HOME' => xdg.to_s)
  xdg_env.delete('GOOSETEST_CACHE')
  run_fixture(cli, ['test', '--project', project, '--compiler', compiler], work, xdg_env)
  xdg_partition = workspace(xdg / 'goosetest', project) / 'goose_home/default/debug'
  record = compiler_record(log, compiler_argv(project, xdg / 'goosetest', 'default', '-O0',
                                              '--debug'))
  assert_equal(xdg_partition.to_s, record['home'], 'XDG cache home')
  assert(xdg_partition.directory?)

  write_case(project, test_root, 0)
  fake_home = work / 'home ;$(literal)'
  home_env = env.merge('HOME' => fake_home.to_s)
  home_env.delete('GOOSETEST_CACHE')
  home_env.delete('XDG_CACHE_HOME')
  run_fixture(cli, ['test', '--project', project, '--compiler', compiler], work, home_env)
  home_partition = workspace(fake_home / '.cache/goosetest', project) / 'goose_home/default/debug'
  record = compiler_record(log, compiler_argv(project, fake_home / '.cache/goosetest', 'default',
                                              '-O0', '--debug'))
  assert_equal(home_partition.to_s, record['home'], 'HOME cache home')
  assert(home_partition.directory?)

  # A relative base is rejected outright, and bare compiler names still resolve through PATH.
  write_case(project, test_root, 0)
  relative_root = 'relative cache ;$(literal)'
  rejected = run_fixture(cli, ['test', '--project', project, '--cache-root', relative_root,
                               '--compiler', compiler], work, env, 2)
  assert_includes(rejected.stderr, 'check --cache-root'.b)
  assert(!(project / relative_root).exist?)
  project_env = env.merge('PATH' => project.to_s + File::PATH_SEPARATOR + env['PATH'])
  run_fixture(cli, ['test', '--project', project, '--cache-root', absolute_cache,
                    '--compiler', compiler.basename], work, project_env)
  record = compiler_record(log, compiler_argv(project, absolute_cache, 'default', '-O0', '--debug'))
  assert_equal(project_env['PATH'], record['path'], 'bare compiler PATH')

  # The launched test executable keeps the caller's absent or empty value.
  [nil, ''].each do |inherited|
    write_case(project, test_root, 0, true)
    child_env = env.dup
    if inherited.nil?
      child_env.delete('GOOSE_HOME')
    else
      child_env['GOOSE_HOME'] = inherited
    end
    run_fixture(cli, ['test', '--project', project, '--profile', 'debug',
                      '--cache-root', absolute_cache, '--compiler', compiler], work, child_env)
    record = compiler_record(log, compiler_argv(project, absolute_cache, 'default', '-O0', '--debug'))
    assert_equal((workspace(absolute_cache, project) / 'goose_home/default/debug').to_s,
                 record['home'], 'inherited home cache')
  end

  # Configured target key is separate from legacy default, even with the same root/profile.
  configured = work / 'configured core'
  core_tests = make_project(configured, repo.to_s, true)
  write_case(configured, core_tests, 0)
  configured_cache = work / 'shared cache'
  run_fixture(cli, ['list', '--project', configured], work, env)
  assert(!configured_cache.exist?)
  disabled = run_fixture(cli, ['check-mirror', '--project', configured], work, env, 2)
  assert_includes(disabled.stderr, 'disabled'.b)
  assert(!configured_cache.exist?)
  run_fixture(cli, ['test', '--project', configured, '--cache-root', configured_cache,
                    '--compiler', compiler], work, env)
  record = compiler_record(log, compiler_argv(configured, configured_cache, 'core', '-O0', '--debug'))
  core_home = workspace(configured_cache, configured) / 'goose_home/core/debug'
  assert_equal(core_home.to_s, record['home'], 'configured cache home')
  assert(core_home.directory?)
  assert(!(workspace(configured_cache, configured) / 'goose_home/default').exist?)

  # Cache directories are compiler-owned: source regeneration never prunes them.
  core_sentinel = core_home / 'must-survive'
  core_sentinel.write_text('keep')
  write_case(configured, core_tests, 0)
  run_fixture(cli, ['test', '--project', configured, '--cache-root', configured_cache,
                    '--compiler', compiler], work, env)
  assert_equal('keep', core_sentinel.read_text)

  # Offline compilation failure cannot execute or leave the previous test binary.
  binary = workspace(configured_cache, configured) / 'core/tests'
  assert(binary.exist?)
  (configured / core_tests / 'value_test.goose').write_text(
    "namespace value_test;\nimport goosetest;\nimport not_a_real_offline_dependency;\n" \
    'fn test_profile(t: goosetest::Test&) { t.assert_true(true); }' + "\n"
  )
  failed = run_fixture(cli, ['test', '--project', configured, '--offline',
                             '--cache-root', configured_cache, '--compiler', compiler],
                       work, env, 2)
  assert_includes(failed.stderr, 'compilation'.b)
  assert(!binary.exist?, 'failed offline compilation left a stale test executable')

  # The same recovery and hook contract must hold in debug and optimized C builds.
  recovery = work / 'recovery consumer'
  recovery_tests = make_project(recovery, repo.to_s)
  (recovery / 'src/disabled.goose').write_text("namespace disabled;\n")
  write_recovery_cases(recovery, 0)
  recovery_cache = work / 'recovery compiler cache'
  case_ids = {
    'test/value_test.goose::value_test::test_case_a' => 'PASS',
    'test/value_test.goose::value_test::test_case_b' => 'FAIL',
    'test/value_test.goose::value_test::test_case_c' => 'FAIL',
    'test/value_test.goose::value_test::test_case_d' => 'PASS',
    'test/disabled_test.goose::disabled_test::test_disabled' => 'SKIP'
  }
  [['debug', 0, '-O0', '--debug'], ['optimized', 1, '-O2', nil]].each do |profile, mode, optimize, debug|
    write_recovery_cases(recovery, mode)
    expected_argv = compiler_argv(recovery, recovery_cache, 'default', optimize, debug)
    result = run_fixture(cli, ['test', '--project', recovery, '--profile', profile,
                               '--cache-root', recovery_cache, '--compiler', compiler],
                         work, env, 1)
    record = compiler_record(log, expected_argv)
    assert_equal((workspace(recovery_cache, recovery) / 'goose_home/default' / profile).to_s,
                 record['home'], 'recovery cache home')
    reports = {}
    result.stdout.scan(/^(PASS|FAIL|SKIP|NOT RUN|ERROR) ([^ ]+) /).each do |status, identity|
      reports[identity.force_encoding('UTF-8')] = status
    end
    assert_equal(case_ids, reports, "recovery reports #{profile}")
    events = result.stdout.lines.map(&:chomp).select { |line| line.start_with?('EVENT ') }
    assert_equal(['EVENT BEFORE A', 'EVENT AFTER A', 'EVENT BEFORE B',
                  'EVENT SOFT CONTINUES', 'EVENT AFTER B', 'EVENT ACQUIRE C',
                  'EVENT BODY C', 'EVENT CLEANUP C', 'EVENT BEFORE D',
                  'EVENT BODY D', 'EVENT AFTER D'], events, "recovery events #{profile}")
    assert(result.stdout.include?('soft check failure'.b) &&
           result.stdout.include?('case_b hard failure'.b))
    assert_includes(result.stdout, 'case_c body failure'.b)
    assert(result.stdout.include?('expected: <5>'.b) && result.stdout.include?('actual: <4>'.b))
    assert(!result.stdout.include?('NEVER CASE B'.b) && !result.stdout.include?('NEVER CASE C'.b))
    assert(!result.stdout.include?('NEVER DISABLED'.b))
    assert_includes(result.stdout, 'Cases: 2 passed, 2 failed, 1 skipped, 0 errors, 0 not run'.b)

    fail_fast = run_fixture(cli, ['test', '--project', recovery, '--profile', profile,
                                  '--cache-root', recovery_cache, '--compiler', compiler,
                                  '--fail-fast'], work, env, 1)
    compiler_record(log, expected_argv)
    stopped_reports = {}
    fail_fast.stdout.scan(/^(PASS|FAIL|SKIP|NOT RUN|ERROR) ([^ ]+) /).each do |status, identity|
      stopped_reports[identity.force_encoding('UTF-8')] = status
    end
    assert_equal('PASS', stopped_reports['test/value_test.goose::value_test::test_case_a'])
    assert_equal('FAIL', stopped_reports['test/value_test.goose::value_test::test_case_b'])
    assert_equal('NOT RUN', stopped_reports['test/value_test.goose::value_test::test_case_c'])
    assert_equal('NOT RUN', stopped_reports['test/value_test.goose::value_test::test_case_d'])
    assert_equal('SKIP', stopped_reports['test/disabled_test.goose::disabled_test::test_disabled'])
    stopped_events = fail_fast.stdout.lines.map(&:chomp).select { |line| line.start_with?('EVENT ') }
    assert_equal(['EVENT BEFORE A', 'EVENT AFTER A', 'EVENT BEFORE B',
                  'EVENT SOFT CONTINUES', 'EVENT AFTER B'], stopped_events,
                 "fail-fast events #{profile}")
    disabled_only = run_fixture(cli, ['test', '--project', recovery, '--profile', profile,
                                      '--cache-root', recovery_cache, '--compiler', compiler,
                                      '--filter', '::test_disabled'], work, env)
    compiler_record(log, expected_argv)
    assert_includes(disabled_only.stdout, '0 passed, 0 failed, 1 skipped'.b)
    assert(!disabled_only.stdout.include?('NEVER DISABLED'.b))
    assert(disabled_only.stdout.lines.none? { |line| line.start_with?('EVENT ') })
  end

  fatal = work / 'fatal recovery consumer'
  fatal_tests = make_project(fatal, repo.to_s)
  write_case(fatal, fatal_tests, 0)
  (fatal / fatal_tests / 'value_test.goose').write_text(
    "namespace value_test;\nimport goosetest;\n" \
    'fn test_fatal(t: goosetest::Test&) { assert(false); }' + "\n"
  )
  fatal_cache = work / 'fatal compiler cache'
  fatal_cache_workspace = workspace(fatal_cache, fatal) / 'default'
  fatal_binary = fatal_cache_workspace / 'tests'
  fatal_completion = fatal_cache_workspace / 'completion'
  [['debug', '-O0', '--debug'], ['optimized', '-O2', nil]].each do |profile, optimize, debug|
    fatal_argv = compiler_argv(fatal, fatal_cache, 'default', optimize, debug)
    result = run_fixture(cli, ['test', '--project', fatal, '--profile', profile,
                               '--cache-root', fatal_cache, '--compiler', compiler],
                         work, env, 2)
    compiler_record(log, fatal_argv)
    assert(result.stderr.include?('execution'.b) && result.stderr.include?('incomplete'.b))
    assert(!result.stdout.match(/^(?:PASS|FAIL) /m), 'fatal run reported a case', result.stdout)
    assert(fatal_binary.exist?)
    assert(!fatal_completion.exist?)
  end

  version = run_capture(['goose', 'version'], timeout: 15)
  assert_equal(0, version.status, 'goose version')
  puts "profile recovery/cache tests passed with #{version.stdout.strip} on " \
       "#{RbConfig::CONFIG['host_os']} #{RbConfig::CONFIG['host_cpu']}"
end
