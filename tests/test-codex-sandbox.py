#!/usr/bin/env -S python3 -I
"""Manual live probe, no model/API calls: python3 -I tests/test-codex-sandbox.py."""
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import tomllib

REPO = Path(__file__).resolve().parents[1]
failures = 0
with tempfile.TemporaryDirectory(prefix='.sandbox-probe-', dir=REPO) as work, tempfile.TemporaryDirectory(prefix='ai-task-probe-') as private:
    workdir = Path(work)
    private = Path(private)
    for name in ('home', 'codex', 'run'):
        (private / name).mkdir(mode=0o700)
    for name in ('.config/aider/.env', '.ssh/id_test', 'other-proj/.env'):
        target = private / 'home' / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text('fake secret\n')
    (workdir / '.env.local').write_text('workdir secret\n')
    secret = workdir / 'sentinel'
    secret.write_text('private sentinel\n')
    visible = workdir / 'visible'
    visible.write_text('workdir readable\n')
    env = dict(os.environ, HOME=str(private / 'home'), CODEX_HOME=str(private / 'codex'),
               AI_SANDBOX="1", AI_PROJECT=work, AI_RUN=str(private / 'run'), AI_SANDBOX_DENY_EXTRA="\n".join((str(secret), str(private / "home/.config/aider/.env"))))
    for write in (False, True):
        generated = sp.check_output([sys.executable, '-I', str(REPO / 'share/codex-permissions.py'),
                                     str(REPO / 'share/sandbox-deny.txt'), str(int(write)), work], env=env, text=True)
        filesystem = tomllib.loads(generated)['permissions']['ai-task']['filesystem']
        denies = [path for path, access in filesystem.items() if access == 'none']
        assert not any(path.startswith('/**') or '**' in path for path in denies)
        parents = [path for path in denies if not any(c in path for c in '*?[')]
        assert not any(path.startswith(parent.rstrip('/') + '/')
                       for path in denies for parent in parents if path != parent)
        assert filesystem[str(private / 'codex')] == 'none'
        assert filesystem[str(private / 'home/other-proj/.env')] == 'none'
        assert str(private / 'home/.claude/.credentials.json') not in filesystem
        assert filesystem[str(workdir / '.env*')] == 'none'
        for name in ('.config/aider', '.ssh'):
            assert filesystem[str(private / 'home' / name)] == 'none'
        print(f'PASS {"workspace" if write else "read-only"}: profile invariants')
        if '--unit-only' in sys.argv:
            continue
        args = ['codex', 'sandbox', '-P', 'ai-task', '-C', work]
        for line in generated.splitlines():
            args += ['-c', line]
        checks = [
            ('deny sentinel', ['/bin/cat', str(secret)], False, 'Permission denied'),
            ('deny aider dotenv', ['/bin/cat', str(private / 'home/.config/aider/.env')], False, 'Permission denied'),
            ('deny ssh key', ['/bin/cat', str(private / 'home/.ssh/id_test')], False, 'Permission denied'),
            ('deny nested dotenv', ['/bin/cat', str(private / 'home/other-proj/.env')], False, 'Permission denied'),
            ('deny workdir dotenv', ['/bin/cat', str(workdir / '.env.local')], False, 'Permission denied'),
            ('read workdir', ['/bin/cat', str(visible)], True, 'workdir readable'),
            ('write workdir', ['/bin/sh', '-c', 'printf written > output'], write, '' if write else 'Permission denied'),
        ]
        for label, command, success, expected in checks:
            result = sp.run(args + ['--'] + command, env=env, capture_output=True, text=True, timeout=60)
            output = result.stdout + result.stderr
            passed = (result.returncode == 0) == success and (expected in output or (label == 'write workdir' and not write and 'Read-only file system' in output))
            if label == 'write workdir' and write:
                output_file = workdir / 'output'
                passed = passed and output_file.is_file() and output_file.read_text() == 'written'
            print(f'{"PASS" if passed else "FAIL"} {"workspace" if write else "read-only"}: {label}; rc={result.returncode}')
            print(output.rstrip())
            failures += not passed
sys.exit(bool(failures))
