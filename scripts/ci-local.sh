#!/usr/bin/env bash
# Run the supported Verify workflow against an isolated copy of the working tree.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v docker >/dev/null 2>&1 || { echo 'ci-local: Docker is missing' >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo 'ci-local: Docker daemon is unavailable' >&2; exit 1; }
command -v python3 >/dev/null || { echo 'ci-local: Python 3 is required' >&2; exit 1; }
snapshot=$(mktemp -d)
trap 'rm -rf -- "$snapshot"' EXIT
python3 - "$root" "$snapshot" <<'PY'
import pathlib
import re
import shlex
import sys

root, target = map(pathlib.Path, sys.argv[1:])
lines = (root / '.github/workflows/verify.yml').read_text().splitlines()
# This deliberately supports only this workflow's declarative subset. Changes to
# execution semantics must be implemented here rather than silently ignored.
header = '''name: Verify
on:
  pull_request:
  push:
    branches: [main]
  workflow_dispatch:
permissions:
  contents: read
concurrency:
  group: verify-${{ github.ref }}
  cancel-in-progress: true
jobs:
  verify:
    runs-on: ubuntu-latest
    timeout-minutes: 20
    container:
      image: ubuntu:26.04
    env:
      DEBIAN_FRONTEND: noninteractive
      LANG: C.UTF-8
      TERM: xterm-256color
    steps:'''.splitlines()

def fail(message):
    sys.exit('ci-local: unsupported YAML: ' + message)

try:
    start = lines.index('    steps:') + 1
except ValueError:
    fail('missing steps')
if [line for line in lines[:start] if line.strip() and not line.lstrip().startswith('#')] != header:
    fail('workflow header (only the documented Verify schema is supported)')
steps = []
i = start
checkout = 0
while i < len(lines):
    line = lines[i]
    i += 1
    if not line.strip() or line.lstrip().startswith('#'):
        continue
    if line == '      - uses: actions/checkout@v4':
        if len(steps) != 1:
            fail('checkout must follow Dependencies')
        checkout += 1
        continue
    match = re.fullmatch(r'      - name: ([A-Za-z0-9 ()/-]+)', line)
    if not match or i >= len(lines):
        fail(line)
    name = match[1]
    run = lines[i]
    i += 1
    if not run.startswith('        run: '):
        fail(run)
    body = run[len('        run: '):]
    if body == '|':
        block = []
        while i < len(lines) and (lines[i].startswith('          ') or not lines[i].strip()):
            block.append(lines[i][10:])
            i += 1
        body = '\n'.join(block)
    elif not body or body[0] in '|>\'"{[&*!' or '${{' in body:
        fail(run)
    if '${{' in body:
        fail('expressions in run blocks')
    steps.append((name, body))
if checkout != 1 or not steps or steps[0][0] != 'Dependencies':
    fail('expected Dependencies followed by one checkout action')
runner = ['#!/bin/bash', 'set -euo pipefail',
          'step="container setup"',
          'trap \'rc=$?; echo "ci-local: FAILED step: $step (exit $rc)" >&2; exit "$rc"\' ERR',
          'cp -a /input/tree /workspace', 'cd /workspace',
          'export GITHUB_WORKSPACE=/workspace DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 TERM=xterm-256color',
          # Docker's default apt configuration deletes downloaded packages.
          'rm -f /etc/apt/apt.conf.d/docker-clean',
          'mkdir -p /root/.cargo', 'export CARGO_HOME=/root/.cargo']
for n, (name, body) in enumerate(steps):
    path = target / f'step-{n}.sh'
    path.write_text('set -euo pipefail\n' + body + '\n')
    runner += ['step=' + shlex.quote(name), 'echo "ci-local: STEP: $step"',
               f'bash /input/step-{n}.sh']
    if n == 0:
        runner += ['step="snapshot repository"',
                   'git config --global --add safe.directory /workspace', 'git init -q', 'git config user.name "Local CI"',
                   'git config user.email "ci@example.invalid"',
                   'git add .', 'git commit -qm "Working tree snapshot"']
runner += ['echo "ci-local: PASS"']
(target / 'run.sh').write_text('\n'.join(runner) + '\n')
PY
mkdir "$snapshot/tree"
# Copy tracked and untracked files, but not ignored ones, as a clean CI checkout would.
git -C "$root" ls-files -z -co --exclude-standard |
  tar -C "$root" --null --ignore-failed-read -T - -cf - | tar -C "$snapshot/tree" -xf -
start=$SECONDS
docker run --rm \
  --mount "type=bind,src=$snapshot,dst=/input,readonly" \
  --mount type=volume,src=ai-tiers-ci-apt,dst=/var/cache/apt \
  --mount type=volume,src=ai-tiers-ci-cargo,dst=/root/.cargo/registry \
  ubuntu:26.04 bash /input/run.sh
printf 'ci-local: elapsed %ss\n' "$((SECONDS - start))"
