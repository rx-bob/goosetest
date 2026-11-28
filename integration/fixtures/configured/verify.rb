# frozen_string_literal: true

# Exercise the configured zero-root pipeline from an unrelated caller cwd: no authored entry,
# an in-project build sidecar, and every cached artifact under the workspace cache.

require_relative '../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
repo = Pathname.new(__dir__).parent.parent.parent

DEFAULT_SUITE = "namespace url_test;\nimport goosetest;\nimport os;\n" \
                "import tests.request.support;\n" \
                "fn test_a_failure(t: goosetest::Test&) { t.assert_eq(1, 2); }\n" \
                "fn test_b_pass(t: goosetest::Test&) { var data: u8[>..] = []; " \
                "t.assert_true(read_file(\"resource\", data)); " \
                "t.assert_eq(\"project cwd\\n\", data); " \
                "t.assert_eq(42, support::value()); }\n"

def write_project(root, suite = nil)
  tests = root / 'tests/request'
  tests.mkdir(parents: true)
  (tests / 'support.goose').write_text(
    "namespace support;\nfn value() -> i64 { return 42; }\n"
  )
  (root / 'resource').write_text("project cwd\n")
  (tests / 'url_test.goose').write_text(suite || DEFAULT_SUITE)
  config = {
    'version' => 1,
    'targets' => [{
      'name' => 'core',
      'build' => 'goosetest_core.build',
      'tests' => [{ 'path' => 'tests/request', 'kind' => 'unit' }],
      'mirror' => { 'policy' => 'off', 'pairs' => [] }
    }]
  }
  (root / 'goosetest.json').write_text(json_dump(config))
end

def project_at(base, name, repo)
  root = base / name
  root.mkdir
  link = base / 'goosetest'
  link.symlink_to(repo) unless link.exist?
  write_project(root)
  native = root / 'native'
  native.mkdir
  (native / 'marker.c').write_text("int configured_marker(void) { return 1; }\n")
  (root / 'goosetest_core.build').write_text('c_sources = ["native/marker.c"];' + "\n")
  root
end

def workspace(base, project)
  base / Digest::SHA256.hexdigest(project.realpath.to_s)
end

def ephemeral_clean(root)
  !(root / '.goosetest_runner.goose').exist? && !(root / '.goosetest_runner.build').exist?
end

def project_state(root)
  state = {}
  FixtureSupport.recursive_paths(root).each do |path|
    relative = path.relative_path_from(root).to_s
    # The coverage report is the one documented project write.
    next if relative == 'coverage' || relative.start_with?('coverage/')

    state[relative] = path.file? ? FixtureSupport.digest(path) : 'dir'
  end
  state
end

Dir.mktmpdir('goosetest-configured-') do |temporary|
  work = Pathname.new(temporary)
  workspace_root = work / 'workspace'
  workspace_root.mkpath
  env = FixtureSupport.environment(
    'GOOSE_HOME' => (work / 'cache').to_s,
    'GOOSETEST_CACHE' => workspace_root.to_s
  )

  run_case = lambda do |args, cwd, status = 0, contains = ''.b|
    result = FixtureSupport.run_capture([cli, *args], chdir: cwd, env: env, timeout: 180)
    FixtureSupport.assert(result.status == status, 'unexpected status',
                          [args, result.status, result.stdout, result.stderr])
    FixtureSupport.assert_includes(result.stdout + result.stderr, contains, 'missing output')
    result
  end

  # Run from another cwd: the config, test resource, and package all resolve from the
  # project root, while the binary and completion record live in the workspace cache.
  good = project_at(work, 'consumer with spaces', repo)
  before_build = (good / 'goosetest_core.build').read_bytes
  before_state = project_state(good)
  ws = workspace(workspace_root, good)
  listed = run_case.call(['list', '--project', good], work, 0,
                         'core::tests/request/url_test.goose::url_test::test_a_failure'.b)
  FixtureSupport.assert_includes(listed.stdout,
                                 'core::tests/request/url_test.goose::url_test::test_b_pass'.b)
  FixtureSupport.assert(!listed.stdout.include?('support.goose'.b))
  run_case.call(['check-mirror', '--project', good], work, 2,
                'Mirror enforcement is disabled'.b)
  failed = run_case.call(['test', '--project', good], work, 1,
                         'core::tests/request/url_test.goose::url_test::test_a_failure'.b)
  FixtureSupport.assert_includes(failed.stdout,
                                 'core::tests/request/url_test.goose::url_test::test_b_pass'.b)
  FixtureSupport.assert_includes(failed.stdout, 'expected: <1> actual: <2>'.b)
  FixtureSupport.assert_equal(before_build, (good / 'goosetest_core.build').read_bytes,
                              'build sidecar changed')
  FixtureSupport.assert_equal(before_state, project_state(good), 'project mutated by a run')
  FixtureSupport.assert(ephemeral_clean(good), 'ephemeral runner left behind')
  FixtureSupport.assert((ws / 'core/tests').file?, 'cached binary missing')
  FixtureSupport.assert_equal("1\n", (ws / 'core/completion').read_text, 'completion record')
  FixtureSupport.assert(!(good / 'goosetest_generated').exist?, 'generated tree created')
  FixtureSupport.assert(!(good / '.goosetest_runner.goose').exist?, 'runner left behind')

  # A repeated run refreshes the cached completion record and keeps the project unchanged.
  (ws / 'core/completion').unlink
  run_case.call(['test', '--project', good], work, 1, '1 failed'.b)
  FixtureSupport.assert_equal(before_state, project_state(good), 'repeated run mutated project')
  FixtureSupport.assert_equal("1\n", (ws / 'core/completion').read_text, 'completion refreshed')

  # A later passing case demonstrates normal success after the failure.
  (good / 'tests/request/url_test.goose').write_text(
    "namespace url_test;\nimport goosetest;\nimport os;\nimport tests.request.support;\n" \
    "fn test_a_pass(t: goosetest::Test&) { var data: u8[>..] = []; " \
    "t.assert_true(read_file(\"resource\", data)); " \
    "t.assert_eq(\"project cwd\\n\", data); t.assert_eq(42, support::value()); }\n" \
    "fn test_b_pass(t: goosetest::Test&) { t.assert_eq(42, support::value()); }\n"
  )
  run_case.call(['test', '--project', good], work, 0, '2 passed'.b)
  FixtureSupport.assert_equal("0\n", (ws / 'core/completion').read_text, 'passing completion')
  FixtureSupport.assert(ephemeral_clean(good), 'passing run left an ephemeral runner')

  text = (good / 'tests/request/url_test.goose').read_text
                                      .gsub('tests.request.support', 'tests.request.absent')
  (good / 'tests/request/url_test.goose').write_text(text)
  run_case.call(['test', '--project', good], work, 2, 'compilation'.b)
  FixtureSupport.assert(!(ws / 'core/tests').exist?, 'stale binary survived a failed build')
  FixtureSupport.assert(ephemeral_clean(good), 'failed build left the ephemeral runner')

  # Preflight validates the configured build path before any project write.
  missing = project_at(work, 'missing build', repo)
  (missing / 'goosetest_core.build').unlink
  run_case.call(['test', '--project', missing], work, 2, 'must be a regular file'.b)
  FixtureSupport.assert(ephemeral_clean(missing), 'preflight failure wrote an ephemeral runner')
  FixtureSupport.assert(!(workspace(workspace_root, missing) / 'core/tests').exist?,
                        'preflight failure compiled a binary')

  linked = project_at(work, 'linked build', repo)
  outside = work / 'outside.build'
  outside.write_text('c_sources = [];' + "\n")
  (linked / 'goosetest_core.build').unlink
  File.symlink(outside.to_s, (linked / 'goosetest_core.build').to_s)
  run_case.call(['test', '--project', linked], work, 2, 'must be a regular file'.b)
  FixtureSupport.assert(ephemeral_clean(linked), 'symlinked build wrote an ephemeral runner')

  # A pure-Goose target after a native target compiles without the previous sidecar.
  multiple = project_at(work, 'multiple targets', repo)
  other = multiple / 'tests/other'
  other.mkdir
  (other / 'other_test.goose').write_text(
    "namespace other_test;\nimport goosetest;\nimport tests.request.support;\n" \
    "fn test_other(t: goosetest::Test&) { t.assert_eq(42, support::value()); }\n"
  )
  config = FixtureSupport.json_load(multiple / 'goosetest.json')
  second = config['targets'][0].dup
  second['name'] = 'other'
  second.delete('build')
  second['tests'] = [{ 'path' => 'tests/other', 'kind' => 'unit' }]
  config['targets'] << second
  (multiple / 'goosetest.json').write_text(FixtureSupport.json_dump(config))
  selected = run_case.call(['list', '--project', multiple, '--target', 'core'], work, 0,
                           'core::tests/request/url_test.goose'.b)
  FixtureSupport.assert(!selected.stdout.include?('other::'.b))
  run_case.call(['test', '--project', multiple], work, 1, '1 failed'.b)
  FixtureSupport.assert(ephemeral_clean(multiple), 'multi-target run left a sidecar')
  FixtureSupport.assert((workspace(workspace_root, multiple) / 'other/tests').file?,
                        'pure-Goose target did not compile')

  # A configured strict pair uses arbitrary source/test roots and still
  # discovers imported helpers without admitting them as suites.
  strict = project_at(work, 'strict configured mirror', repo)
  (strict / 'src/request').mkdir(parents: true)
  (strict / 'src/request/url.goose').write_text(
    "namespace url;\nfn value() -> i64 { return 42; }\n"
  )
  (strict / 'tests/request/url_test.goose').write_text(
    "namespace url_test;\nimport goosetest;\nimport src.request.url;\n" \
    "import tests.request.support;\n" \
    "fn test_configured_mirror(t: goosetest::Test&) { " \
    "t.assert_eq(42, url::value()); t.assert_eq(42, support::value()); }\n"
  )
  config = FixtureSupport.json_load(strict / 'goosetest.json')
  config['targets'][0]['mirror'] = {
    'policy' => 'strict',
    'pairs' => [{ 'source' => 'src/request', 'tests' => 'tests/request' }]
  }
  (strict / 'goosetest.json').write_text(FixtureSupport.json_dump(config))
  strict_audit = run_case.call(['check-mirror', '--project', strict, '--target', 'core'],
                               work, 0, '1 matched'.b)
  FixtureSupport.assert(!strict_audit.stdout.include?('Mirror enforcement is disabled'.b))
  run_case.call(['test', '--project', strict, '--target', 'core'], work, 0, '1 passed'.b)
  FixtureSupport.assert(ephemeral_clean(strict), 'strict run left an ephemeral runner')
end
puts 'configured target process tests passed'
