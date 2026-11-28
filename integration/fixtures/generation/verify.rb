# frozen_string_literal: true

# Independent single-buffer runner checks. The generator must emit exactly one sentinel-first
# source file, merge project packages with target > top-level > main.goose precedence, and
# never leave a module tree in the project.

require_relative '../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
repo = Pathname.new(__dir__).parent.parent.parent

RUNNER = '.goosetest_runner.goose'
SIDECAR = '.goosetest_runner.build'
SENTINEL = "// goosetest:ephemeral-v1\n".b

def make_package(root, namespace, value)
  root.mkdir(parents: true)
  (root / "#{namespace}.goose").write_text(
    "namespace #{namespace};\nfn value() -> i64 { return #{value}; }\n"
  )
end

def write_test(root, assertions)
  (root / 'test').mkdir(parents: true)
  body = assertions.map { |line| "    #{line}" }.join("\n")
  (root / 'test/a_test.goose').write_text(
    "namespace a_test;\nimport goosetest;\nimport alpha;\nimport beta;\n\n" \
    "fn test_merged(t: goosetest::Test&) {\n#{body}\n}\n"
  )
end

def project_files(root)
  names = recursive_paths(root).reject { |path| path == root }.map do |path|
    path.relative_path_from(root).to_s
  end
  # The coverage report is the one documented project write.
  names.reject { |name| name == 'coverage' || name.start_with?('coverage/') }.sort
end

def added_files(root, baseline)
  project_files(root) - baseline
end

Dir.mktmpdir('goosetest-generation-') do |temporary|
  work = Pathname.new(temporary).realpath
  env = environment('GOOSE_HOME' => (work / 'cache').to_s,
                    'GOOSETEST_RUNTIME' => repo.to_s,
                    'GOOSETEST_CACHE' => (work / 'workspace').to_s)

  make_package(work / 'packages/alpha-main', 'alpha', 1)
  make_package(work / 'packages/alpha-top', 'alpha', 2)
  make_package(work / 'packages/alpha-target', 'alpha', 11)
  make_package(work / 'packages/beta-main', 'beta', 3)
  make_package(work / 'packages/beta-top', 'beta', 22)

  keep = lambda do |root, status: 0|
    result = run_capture([cli, 'test', '--project', root, '--keep-generated'],
                         chdir: work, env: env, timeout: 300)
    assert(result.status == status, 'unexpected status',
           [root.basename.to_s, result.status, result.stdout, result.stderr])
    result
  end

  # Target packages beat top-level packages, which beat harvested main.goose declarations.
  merged = work / 'merged project'
  write_test(merged, ['t.assert_eq(11, alpha::value());', 't.assert_eq(22, beta::value());'])
  (merged / 'test_support').mkdir
  (merged / 'test_support/hooks.goose').write_text(
    "namespace hooks;\nimport os;\n\n" \
    "fn prepare() -> bool {\n    return write_file(\"prepared\", \"1\");\n}\n\n" \
    "fn cleanup() -> bool {\n    return write_file(\"cleaned\", \"1\");\n}\n"
  )
  (merged / 'main.goose').write_text(
    "import alpha from \"../packages/alpha-main\";\n" \
    "import beta from \"../packages/beta-main\";\n"
  )
  (merged / 'native').mkdir
  (merged / 'native/marker.c').write_text("int gt_marker(void) { return 0; }\n")
  (merged / 'linked.build').write_text('c_sources = ["native/marker.c"];' + "\n")
  (merged / 'goosetest.json').write_text(json_dump(
    'version' => 1,
    'packages' => { 'alpha' => '../packages/alpha-top', 'beta' => '../packages/beta-top' },
    'targets' => [{
      'name' => 'merged',
      'tests' => [{ 'path' => 'test', 'kind' => 'unit' }],
      'packages' => { 'alpha' => '../packages/alpha-target' },
      'build' => 'linked.build',
      'setup' => 'test_support.hooks::prepare',
      'teardown' => 'test_support.hooks::cleanup'
    }]
  ))
  baseline = project_files(merged)
  first = keep.call(merged)
  runner = merged / RUNNER
  sidecar = merged / SIDECAR
  source = runner.read_bytes
  assert_equal(SENTINEL, source[0, SENTINEL.bytesize], 'runner is not sentinel first')
  assert_includes(first.stderr, "#{merged}/#{RUNNER}".b)
  lines = source.force_encoding('UTF-8').lines
  packages = lines.select { |line| line.start_with?('import alpha', 'import beta', 'import goosetest') }
                  .map(&:chomp)
  assert_equal(3, packages.length, "unexpected package imports: #{packages.inspect}")
  assert_equal('import alpha from "../packages/alpha-target";', packages[0],
               'target packages must override top-level packages')
  assert_equal('import beta from "../packages/beta-top";', packages[1],
               'top-level packages must override main.goose')
  assert(packages[2].start_with?('import goosetest from "'), 'missing runtime import', packages[2])
  assert_equal(packages.sort, packages, 'package imports are not sorted')
  assert_equal(packages.uniq, packages, 'package imports are not deduplicated')
  hooks = lines.select { |line| line.start_with?('import test_support.hooks') }
  assert_equal(1, hooks.length, "hook module imported more than once: #{hooks.inspect}")
  assert_equal(['import test_support.hooks;'], hooks.map(&:chomp))
  assert_equal(1, lines.count { |line| line.start_with?('import test.a_test') },
               'test module imported more than once')
  main = lines[lines.index("fn main() {\n")..].join
  assert_includes(main, 'hooks::prepare()')
  assert_includes(main, 'hooks::cleanup()')
  assert_includes(main, 'exit(status);')
  assert(sidecar.file?, 'configured build sidecar was not mirrored')
  assert_equal(SENTINEL, sidecar.read_bytes[0, SENTINEL.bytesize], 'sidecar lost the sentinel')
  assert_includes(sidecar.read_bytes, 'native/marker.c')
  assert_equal([RUNNER, SIDECAR, 'cleaned', 'prepared'].sort, added_files(merged, baseline).sort,
               'generation added project files beyond the pair and hook markers')
  assert((merged / 'prepared').file? && (merged / 'cleaned').file?, 'hooks did not run')

  # Identical inputs produce byte-identical output, including the out-of-tree completion path.
  keep.call(merged)
  assert_equal(source, (merged / RUNNER).read_bytes, 'generation is not deterministic')

  # main.build is mirrored when no target build is configured, and main.goose supplies packages.
  legacy = work / 'legacy project'
  (legacy / 'src').mkdir(parents: true)
  (legacy / 'src/a.goose').write_text("namespace a;\n")
  write_test(legacy, ['t.assert_eq(1, alpha::value());', 't.assert_eq(3, beta::value());'])
  (legacy / 'main.goose').write_text(
    "import alpha from \"../packages/alpha-main\";\n" \
    "import beta from \"../packages/beta-main\";\n"
  )
  (legacy / 'native').mkdir
  (legacy / 'native/mirror.c').write_text("int gt_mirror(void) { return 0; }\n")
  (legacy / 'main.build').write_text('c_sources = ["native/mirror.c"];' + "\n")
  baseline = project_files(legacy)
  keep.call(legacy)
  legacy_source = (legacy / RUNNER).read_text
  assert_includes(legacy_source, 'import alpha from "../packages/alpha-main";')
  assert_includes(legacy_source, 'import beta from "../packages/beta-main";')
  legacy_sidecar = legacy / SIDECAR
  assert(legacy_sidecar.file?, 'main.build was not mirrored')
  assert_equal(SENTINEL, legacy_sidecar.read_bytes[0, SENTINEL.bytesize],
               'main.build lost the sentinel')
  assert_includes(legacy_sidecar.read_text, 'native/mirror.c')
  assert_equal([RUNNER, SIDECAR].sort, added_files(legacy, baseline).sort,
               'main.build run added unexpected files')

  # A project with no main.goose and no config resolves the runtime from the environment.
  bare = work / 'bare project'
  (bare / 'src').mkdir(parents: true)
  (bare / 'src/a.goose').write_text("namespace a;\n")
  (bare / 'test').mkdir
  (bare / 'test/a_test.goose').write_text(
    "namespace a_test;\nimport goosetest;\n" \
    'fn test_one(t: goosetest::Test&) { t.assert_true(true); }'
  )
  baseline = project_files(bare)
  keep.call(bare)
  bare_source = (bare / RUNNER).read_bytes
  assert_equal(SENTINEL, bare_source[0, SENTINEL.bytesize], 'bare runner is not sentinel first')
  assert_includes(bare_source, 'import goosetest from "')
  assert(!bare_source.include?('from "../packages'), 'bare project invented package imports')
  assert(!(bare / SIDECAR).exist?, 'bare project staged a build sidecar')
  assert_equal([RUNNER], added_files(bare, baseline), 'bare run added unexpected files')

  # A normal run (no --keep-generated) leaves nothing behind in any project.
  [merged, legacy, bare].each do |root|
    result = run_capture([cli, 'test', '--project', root], chdir: work, env: env, timeout: 300)
    assert(result.status.zero?, 'clean run failed', [root.basename.to_s, result.stderr])
    assert(!(root / RUNNER).exist? && !(root / SIDECAR).exist?, 'clean run left the pair behind')
  end

  # The direct generator oracle proves single-file output and a deterministic size overflow.
  oracle = work / 'generation-oracle'
  run_checked(['goose', 'build', '--debug', repo / 'test_support/oracles/generation_test.goose',
               '-o', oracle], chdir: work, env: env, timeout: 300)
  first_dest = work / 'first-generation'
  second_dest = work / 'second-generation'
  [first_dest, second_dest].each do |destination|
    run_checked([oracle, legacy, destination], chdir: work, env: env, timeout: 120)
  end
  oracle_runner = first_dest / 'runner.goose'
  assert_equal(['runner.goose'], first_dest.children.map { |path| path.basename.to_s },
               "oracle emitted more than one module: #{first_dest.children.map(&:to_s)}")
  assert_equal(oracle_runner.read_bytes, (second_dest / 'runner.goose').read_bytes,
               'oracle output is not deterministic')
  assert_equal(SENTINEL, oracle_runner.read_bytes[0, SENTINEL.bytesize],
               'oracle output is not sentinel first')
  tiny_dest = work / 'tiny-generation'
  tiny = run_capture([oracle, legacy, tiny_dest, 'tiny'], chdir: work, env: env, timeout: 120)
  assert_equal(2, tiny.status, "tiny budget did not fail: #{[tiny.stdout, tiny.stderr].inspect}")
  assert_includes(tiny.stdout + tiny.stderr, 'max_source_bytes exceeded'.b)
  assert(!(tiny_dest / 'runner.goose').exist?, 'overflow wrote a partial runner')
end
puts 'generation compile tests passed'
