# Ephemeral staging and owned execution outputs

`staging` joins bounded generation with the CLI-only native filesystem boundary.
The importable assertion runtime has no staging or native dependency.

A run touches the project directory only through two sentinel-guarded files, and
only while the compiler runs. Everything persistent lives in the workspace cache
for the project.

## Workspace cache

`staging::workspace(project, base, out)` canonicalizes the project path with
`realpath`, hashes it with SHA-256, and returns an exclusively locked descriptor
for `<base>/<64-hex-key>/`. The base resolves in strict order: `--cache-root`,
`GOOSETEST_CACHE`, `$XDG_CACHE_HOME/goosetest`, `$HOME/.cache/goosetest`.
Relative or empty bases are rejected instead of rebased. Because the key comes from
`realpath`, relative and symlinked spellings of one project share a single cache,
while two distinct checkouts never do.

The workspace directory is created `0700` and opened with `O_NOFOLLOW`; the
`lock` file inside it is opened `O_NOFOLLOW`, required to be a regular file with a
single link, and locked with `flock(LOCK_EX | LOCK_NB)`. Contention (`EWOULDBLOCK`
or `EAGAIN`) is reported distinctly from a staging defect, so an aborted second run
never replaces the coverage report the active run owns. Closing the descriptor or
process death releases the lock without leaving a stale lockfile.

`staging::prepare_dirs(workspace, target, profile, coverage)` creates
`<workspace>/<target>/` and
`<workspace>/goose_home/<target>/<profile>[-coverage]/` without shelling out.
The `<target>` segment is the configured target name or `default` for a project
without `goosetest.json`. Derived paths are capped at 4095 bytes.

| Cache path | Contents |
| --- | --- |
| `lock` | Exclusive workspace lock. |
| `goose_home/<target>/<profile>[-coverage]/` | Compiler `GOOSE_HOME` for one target and profile. |
| `<target>/tests` | Compiled test binary. |
| `<target>/completion` | Completion record written after reporting. |
| `coverage/<target>/<profile>/` | Per-target coverage scratch. |

Instrumented and plain objects never share a partition, so toggling coverage may
rebuild. Compiler caches are not test-result caches: each invocation rebuilds its
binary. Nothing in the cache is pruned as generated source; the whole directory is
disposable.

## Sentinel ownership

Every ephemeral file starts with line 1 `// goosetest:ephemeral-v1`. Only two
names are allowed: `.goosetest_runner.goose` and `.goosetest_runner.build`.

`staging::write_ephemeral(project_fd, name, bytes)` rejects any byte buffer that
does not begin with that sentinel. Before replacing an existing entry it inspects
the target with `openat(..., O_RDONLY | O_NOFOLLOW | O_NONBLOCK)` and `fstat`, and
requires a regular file, `st_nlink == 1`, and the exact sentinel prefix. A
directory, symlink, hardlink, or user file without the sentinel is never
overwritten; the call fails with a distinct error and the CLI exits 2 naming the
path.

Content is written to `.goosetest_runner.tmp` created with
`O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW` and mode `0600`, flushed, and renamed
atomically onto the target name. A leftover sentinel-owned temporary file from an
earlier crash is reclaimed on entry, so interruption cannot wedge later runs.

`staging::unlink_ephemeral(project_fd, name)` repeats the ownership check before
unlinking and treats `ENOENT` as success. The CLI calls it for both names as soon
as `goose build` returns, on success, compiler error, or timeout, and always before
the test binary starts. `--keep-generated` skips the unlink and prints the retained
runner path to stderr.

`SIGINT` and `SIGTERM` handlers unlink every active sentinel-owned file with
async-signal-safe calls, restore the previous dispositions, and re-raise so the
conventional interruption status reaches the shell. A `SIGKILL` cannot be caught;
the sentinel check makes the next run reclaim those stale files safely instead of
refusing to proceed.

## Execution outputs

`tests` and `completion` under `<workspace>/<target>/` are reserved,
staging-owned execution outputs. `staging::reset_file` removes the previous binary
and completion record before compilation, requiring a regular non-linked file, so
a successful old run can never supply new execution or completion evidence. A
reset error prevents compilation; a compiler failure prevents execution.

The child runs as `<workspace>/<target>/tests --goosetest-completion` with the
project directory as cwd. `staging::completion_file` then requires exactly the
expected status digit followed by a newline (`<status>\n`) at
`<workspace>/<target>/completion`. A missing, malformed, linked, or mismatched
record makes the run incomplete with status 2, which rejects an early `exit(0)` or
`exit(1)`. This detects accidental premature termination, not deliberately forged
results by project code.

## Coverage scratch

`coverage::prepare` receives the workspace, the target, the runner path, and the
cached binary. It places `child_root` at
`<workspace>/coverage/<target>/<profile>/`, `object_root` at `<workspace>`, and
`tool_binary` at `<workspace>/<target>/tests`. The compiled-file inventory excludes
`.goosetest_runner.goose` from the production denominator, and the symbol mapping
filters generated `gt_*` helpers, so the report counts authored code only.

## Verification

```sh
goose build --debug main.goose -o /tmp/goosetest
/tmp/goosetest test --project . --filter test/platform/
ruby integration/fixtures/artifacts/verify.rb /tmp/goosetest
```

The independent verifier checks repeatability, clean working trees after pass,
assertion failure, and compile failure, sentinel protection for
pre-existing non-sentinel files, symlinks and hardlinks, `--keep-generated`
retention and reporting, stale reclaim after a simulated kill, signal cleanup,
out-of-tree binaries and completion records, concurrent invocation, and stale
executable prevention.

Run the native contract harness with a parent-owned empty temporary directory:

```sh
clang -Wall -Wextra -Werror native/staging.c native/process.c \
    integration/fixtures/artifacts/native_test.c -o /tmp/goosetest-artifacts-native
ruby -rtmpdir -e '
Dir.mktmpdir("goosetest-native-artifacts-") { |project|
  abort "native staging failed" unless system("/tmp/goosetest-artifacts-native", project)
}'
```

It checks workspace base precedence, project-hash stability, `0700` creation and
symlink refusal, lock contention and release, sentinel refusal and reclaim, atomic
replacement through a temporary file and rename, temporary-file recovery,
completion-byte validation, and unchanged user files.
