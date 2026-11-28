# frozen_string_literal: true

# Independent sentinel ownership, reclamation, cancellation, and lock checks for the
# ephemeral runner pair. Nothing here inspects generated modules: the CLI must leave the
# project with only what the user authored.

require_relative '../support'

cli = Pathname.new(ARGV.fetch(0)).expand_path
repo = Pathname.new(__dir__).parent.parent.parent

RUNNER = '.goosetest_runner.goose'
SIDECAR = '.goosetest_runner.build'
TEMP = '.goosetest_runner.tmp'
SENTINEL = "// goosetest:ephemeral-v1\n".b

def build_project(root, passing: true, native: false)
  (root / 'src').mkdir(parents: true)
  (root / 'test').mkdir
  (root / 'src/a.goose').write_text("namespace a;\n")
  body = if passing
           'fn test_a(t: goosetest::Test&) { t.assert_true(true); }'
         else
           'fn test_a(t: goosetest::Test&) { t.assert_eq(1, 2); }'
         end
  (root / 'test/a_test.goose').write_text("namespace a_test;\nimport goosetest;\n#{body}\n")
  return root unless native

  (root / 'native').mkdir
  (root / 'native/marker.c').write_text("int gt_marker(void) { return 0; }\n")
  (root / 'main.build').write_text('c_sources = ["native/marker.c"];' + "\n")
  root
end

def ephemeral_free(root)
  [RUNNER, SIDECAR, TEMP].none? { |name| (root / name).exist? }
end

def project_state(root)
  FixtureSupport.recursive_paths(root).each_with_object({}) do |path, state|
    relative = path.relative_path_from(root).to_s
    next if relative == '.' || relative.start_with?('coverage')

    state[relative] = path.file? ? FixtureSupport.digest(path) : 'dir'
  end
end

Dir.mktmpdir('goosetest-artifacts-') do |temporary|
  work = Pathname.new(temporary)
  env = environment('GOOSE_HOME' => (work / 'cache').to_s,
                    'GOOSETEST_RUNTIME' => repo.to_s,
                    'GOOSETEST_CACHE' => (work / 'workspace').to_s)

  run_case = lambda do |root, status, args: [], cwd: work, contains: ''.b|
    result = run_capture([cli, 'test', '--project', root, *args], chdir: cwd, env: env,
                         timeout: 300)
    assert(result.status == status, 'unexpected status',
           [root.basename.to_s, args, result.status, result.stdout, result.stderr])
    assert_includes(result.stdout + result.stderr, contains, 'missing output')
    result
  end

  # A passing run, an assertion failure, and a compile failure all leave the tree untouched.
  passing = build_project(work / 'passing', passing: true)
  authored = project_state(passing)
  run_case.call(passing, 0, contains: '1 passed'.b)
  assert_equal(authored, project_state(passing), 'passing run mutated the project')
  assert(ephemeral_free(passing), 'passing run left an ephemeral file')

  failing = build_project(work / 'failing', passing: false)
  authored = project_state(failing)
  run_case.call(failing, 1, contains: 'expected: <1> actual: <2>'.b)
  assert_equal(authored, project_state(failing), 'failing run mutated the project')
  assert(ephemeral_free(failing), 'failing run left an ephemeral file')

  broken = build_project(work / 'broken', passing: true)
  (broken / 'test/a_test.goose').write_text(
    "namespace a_test;\nimport goosetest;\nimport absent.package;\n" \
    'fn test_a(t: goosetest::Test&) { t.assert_true(true); }'
  )
  authored = project_state(broken)
  run_case.call(broken, 2, contains: 'compilation'.b)
  assert_equal(authored, project_state(broken), 'compile failure mutated the project')
  assert(ephemeral_free(broken), 'compile failure left an ephemeral file')

  # --keep-generated retains the sentinel-owned pair, including the mirrored sidecar.
  native = build_project(work / 'native keep', native: true)
  build_state = project_state(native)
  kept = run_case.call(native, 0, args: ['--keep-generated'], contains: 'keep-generated:'.b)
  assert_includes(kept.stderr, "#{native}/#{RUNNER}".b)
  [RUNNER, SIDECAR].each do |name|
    path = native / name
    assert(path.file?, "keep-generated dropped #{name}")
    assert_equal(SENTINEL, path.read_bytes[0, SENTINEL.bytesize], "#{name} lost the sentinel")
  end
  assert_includes((native / SIDECAR).read_bytes, 'native/marker.c')
  assert_equal([RUNNER, SIDECAR].sort, (project_state(native).keys - build_state.keys).sort,
               '--keep-generated added unexpected project files')

  # Stale sentinel-owned files (what a SIGKILL leaves behind) are reclaimed by the next run.
  (native / RUNNER).write_bytes(SENTINEL + "// stale runner\n")
  (native / SIDECAR).write_bytes(SENTINEL + "c_sources = [];\n")
  (native / TEMP).write_bytes(SENTINEL + "// stale temp\n")
  run_case.call(native, 0, contains: '1 passed'.b)
  assert(ephemeral_free(native), 'stale sentinel files were not reclaimed')

  # A user file, symlink, or hardlink at the runner path is never modified or removed.
  owned = build_project(work / 'user file')
  (owned / RUNNER).write_text("// user content\n")
  before = (owned / RUNNER).read_bytes
  owner_state = project_state(owned)
  run_case.call(owned, 2, contains: RUNNER.b)
  assert_equal(before, (owned / RUNNER).read_bytes, 'user file was modified')
  assert_equal(owner_state, project_state(owned), 'refused run mutated the project')

  outside = work / 'outside.goose'
  outside.write_text("// outside\n")
  linked = build_project(work / 'symlinked')
  (linked / RUNNER).symlink_to(outside)
  run_case.call(linked, 2, contains: RUNNER.b)
  assert((linked / RUNNER).symlink?, 'symlink was replaced')
  assert_equal("// outside\n", outside.read_text, 'symlink target changed')

  hard = build_project(work / 'hardlinked')
  hard_outside = work / 'hard-outside.goose'
  hard_outside.write_text("// hard target\n")
  File.link(hard_outside.to_s, (hard / RUNNER).to_s)
  run_case.call(hard, 2, contains: RUNNER.b)
  assert_equal(2, File.stat(hard_outside.to_s).nlink, 'hardlink was broken')
  assert_equal("// hard target\n", hard_outside.read_text, 'hardlink target changed')

  user_build = build_project(work / 'user sidecar', native: true)
  (user_build / SIDECAR).write_text("// user build\n")
  run_case.call(user_build, 2, contains: SIDECAR.b)
  assert_equal("// user build\n", (user_build / SIDECAR).read_text, 'user sidecar changed')
  assert(!(user_build / RUNNER).exist?, 'refused sidecar left the runner behind')

  # Coverage provider detection probes "<compiler> toolchain" before the build, so the
  # hostile tree answers probes and hangs only for a real compilation invocation.
  compiler = work / 'slow compiler'
  fixture = Pathname.new(__dir__).parent / 'execution/process_tree.c'
  compiler_source = work / 'compiler.c'
  compiler_source.write_text("#include \"#{fixture}\"\n" \
                             "#include <string.h>\n" \
                             "int main(int argc, char **argv) {\n" \
                             "  if (argc > 1 && (strcmp(argv[1], \"toolchain\") == 0 ||\n" \
                             "                   strcmp(argv[1], \"--version\") == 0)) return 0;\n" \
                             "  gt_pipeline_wait();\n" \
                             "  return 0;\n" \
                             "}\n")
  run_checked(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', compiler_source,
               '-o', compiler], timeout: 60)

  slow = build_project(work / 'slow build', native: true)
  pids = []
  process = FixtureSupport::OwnedProcess.new(
    [cli, 'test', '--project', slow, '--compiler', compiler], chdir: work, env: env
  )
  begin
    ready_by = FixtureSupport.monotonic + 30
    loop do
      ready = slow / 'owned-pids'
      values = ready.exist? ? ready.read_text.split : []
      pids = values.map(&:to_i) if values.length == 2
      break unless pids.empty?

      assert(process.poll.nil?, 'compiler exited before readiness', process.read_err)
      assert(FixtureSupport.monotonic < ready_by, 'compiler process tree never became ready')
      sleep 0.02
    end
    # The active run owns the pair while the build is in flight.
    [RUNNER, SIDECAR].each do |name|
      assert((slow / name).file?, "#{name} was not staged before the build")
    end
    staged = (slow / RUNNER).read_bytes
    # A concurrent run must refuse the project instead of touching the active pair.
    run_case.call(slow, 2, contains: 'execution lock'.b)
    assert_equal(staged, (slow / RUNNER).read_bytes, 'concurrent run rewrote the runner')
    assert(!(slow / 'executed').exist?, 'concurrent run executed a stale binary')
    process.signal(Signal.list.fetch('INT'))
    _stdout, stderr = process.communicate(timeout: 30)
    assert_equal(130, process.returncode, 'cancellation status')
    assert(stderr.include?('compilation for target default failed;'.b), 'missing cancellation detail',
           stderr)
    assert(ephemeral_free(slow), 'cancelled build left the ephemeral pair behind')
  ensure
    if process.poll.nil?
      process.kill
      process.communicate(timeout: 10)
    end
    process.close
    pids.each do |pid|
      Process.kill('KILL', pid)
    rescue Errno::ESRCH
      nil
    end
  end

  # Cancellation released the lock: the next run stages, builds, and cleans up again.
  run_case.call(slow, 0, contains: '1 passed'.b)
  assert(ephemeral_free(slow), 'retry after cancellation left the ephemeral pair behind')
  (slow / 'owned-pids').unlink(missing_ok: true)
end
puts 'ephemeral artifact ownership matrix passed'
