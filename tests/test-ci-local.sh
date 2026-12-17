#!/usr/bin/env bash
# Exercise the Docker contract without starting a container.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/tree/scripts" "$tmp/tree/.github/workflows" "$tmp/bin"
cp "$root/scripts/ci-local.sh" "$tmp/tree/scripts/"
cp "$root/.github/workflows/verify.yml" "$tmp/tree/.github/workflows/"
export CI_LOCAL_TEST_TMP="$tmp"
cat > "$tmp/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ $1 == info ]]; then exit "${STUB_DAEMON_STATUS:-0}"; fi
[[ $1 == run ]] || exit 91
python3 - "$@" <<'PY'
import os
import pathlib
import re
import subprocess
import sys

args = sys.argv[1:]
assert 'ubuntu:26.04' in args
assert 'type=volume,src=ai-tiers-ci-apt,dst=/var/cache/apt' in args
assert 'type=volume,src=ai-tiers-ci-cargo,dst=/root/.cargo/registry' in args
mount = next(a for a in args if a.startswith('type=bind,'))
assert mount.endswith(',dst=/input,readonly')
snapshot = pathlib.Path(mount.split(',')[1][4:])
tree = snapshot / 'tree'
assert not (tree / '.git').exists()
assert (tree / 'dirty').read_text() == 'uncommitted\n'
assert (tree / 'untracked').read_text() == 'untracked\n'
# Independent extraction checks every run block against the generated scripts.
workflow = (tree / '.github/workflows/verify.yml').read_text()
expected = []
for match in re.finditer(r'^      - name: (.+)\n        run: (.*)\n', workflow, re.M):
    name, body = match.groups()
    if body == '|':
        block = []
        for line in workflow[match.end():].splitlines():
            if line and not line.startswith('          '):
                break
            block.append(line[10:])
        body = '\n'.join(block)
    expected.append((name, body))
assert expected
scripts = sorted(snapshot.glob('step-*.sh'), key=lambda p: int(p.stem[5:]))
assert len(scripts) == len(expected)
for script, (_, body) in zip(scripts, expected):
    assert script.read_text().rstrip() == ('set -euo pipefail\n' + body).rstrip()
runner = (snapshot / 'run.sh').read_text()
assert 'git init -q' in runner
assert 'rm -f /etc/apt/apt.conf.d/docker-clean' in runner
assert runner.count('bash /input/step-') == len(expected)
assert "su ci -c" in workflow
# Execute the actual generated sequencing and ERR trap with safe step commands.
start = runner.index('step=Dependencies')
fragment = runner[:runner.index('cp -a /input/tree')] + runner[start:]
fragment = '\n'.join(line for line in fragment.splitlines()
                     if not line.startswith(('git ', 'mkdir ', 'export ')))
fragment = fragment.replace('/input/', str(snapshot) + '/')
for script, (name, body) in zip(scripts, expected):
    script.write_text('exit 23\n' if 'exit 23' in body else 'true\n')
result = subprocess.run(['bash', '-c', fragment], check=False)
with (pathlib.Path(os.environ['CI_LOCAL_TEST_TMP']) / 'calls').open('a') as log:
    log.write(' '.join(args) + '\n')
sys.exit(result.returncode)
PY
STUB
chmod +x "$tmp/bin/docker"
printf 'uncommitted\n' > "$tmp/tree/dirty"
printf 'untracked\n' > "$tmp/tree/untracked"
export PATH="$tmp/bin:$PATH"
run() { "$tmp/tree/scripts/ci-local.sh" > "$tmp/output" 2>&1; }
reject() {
  if run; then echo "FAIL: expected rejection: $1" >&2; exit 1; fi
  grep -q "$1" "$tmp/output"
}
git -C "$tmp/tree" init -q
git -C "$tmp/tree" config user.name 'CI Test'
git -C "$tmp/tree" config user.email 'ci@example.invalid'
printf 'original\n' > "$tmp/tree/dirty"
git -C "$tmp/tree" add scripts .github dirty
git -C "$tmp/tree" commit -qm 'Create the test fixture'
printf 'uncommitted\n' > "$tmp/tree/dirty"
run
grep -q 'ci-local: PASS' "$tmp/output"
echo 'PASS: normal run and workflow parity'
# A .git file must never be dereferenced or copied into the container.
git -C "$tmp/tree" worktree add -q "$tmp/worktree"
cp "$tmp/tree/dirty" "$tmp/tree/untracked" "$tmp/worktree/"
# Run the same fixture from a genuine worktree whose .git is a file.
run() { "$tmp/worktree/scripts/ci-local.sh" > "$tmp/output" 2>&1; }
worktree_git=$(cat "$tmp/worktree/.git")
run
[[ $(cat "$tmp/tree/dirty") == uncommitted ]]
[[ $(cat "$tmp/tree/untracked") == untracked ]]
[[ $(cat "$tmp/worktree/.git") == "$worktree_git" ]]
# Keep later mutation cases in the original repository.
run() { "$tmp/tree/scripts/ci-local.sh" > "$tmp/output" 2>&1; }
echo 'PASS: dirty tree, untracked files, worktree, and unchanged host'
[[ $(wc -l < "$tmp/calls") == 2 ]]
# Snapshot paths differ, but named volume mounts remain identical.
python3 - "$tmp/calls" <<'PY'
import pathlib
import re
import sys
calls = pathlib.Path(sys.argv[1]).read_text().splitlines()
assert re.findall(r'type=volume,\S+', calls[0]) == re.findall(r'type=volume,\S+', calls[1])
PY
echo 'PASS: named cache reuse'
STUB_DAEMON_STATUS=1 reject 'Docker daemon is unavailable'
echo 'PASS: daemon down'
# Keep bash and dirname available while removing Docker from PATH.
mkdir "$tmp/no-docker"
ln -s "$(command -v bash)" "$tmp/no-docker/bash"
ln -s "$(command -v dirname)" "$tmp/no-docker/dirname"
if PATH="$tmp/no-docker" "$tmp/tree/scripts/ci-local.sh" > "$tmp/output" 2>&1; then
  echo 'FAIL: expected missing Docker rejection' >&2
  exit 1
fi
grep -q 'Docker is missing' "$tmp/output"
echo 'PASS: Docker missing'
cp "$tmp/tree/.github/workflows/verify.yml" "$tmp/workflow"
python3 - "$tmp/tree/.github/workflows/verify.yml" <<'PY'
import pathlib
import sys
p = pathlib.Path(sys.argv[1])
p.write_text(p.read_text().replace('run: shellcheck -S warning', 'run: exit 23 # shellcheck -S warning'))
PY
reject 'FAILED step: shellcheck (exit 23)'
! grep -q 'STEP: python' "$tmp/output"
echo 'PASS: exit 23 names failing step and stops subsequent steps'
cp "$tmp/workflow" "$tmp/tree/.github/workflows/verify.yml"
sed -i '/- name: python/a\        if: false' "$tmp/tree/.github/workflows/verify.yml"
reject 'unsupported YAML'
echo 'PASS: unsupported YAML rejection'
cp "$tmp/workflow" "$tmp/tree/.github/workflows/verify.yml"
# An implementation that drops run commands must fail this suite's parity check.
sed -i "s/+ body +/+ 'true' +/" "$tmp/tree/scripts/ci-local.sh"
reject 'AssertionError'
echo 'PASS: runner drift rejection'
echo 'ci-local tests: 8 cases passed'
