"""Portable first-run setup and diagnostics. Uses only the Python standard library."""
import argparse
import contextlib
import io
import json
import os
from pathlib import Path
import platform
import re
import shutil
import shlex
import subprocess
import sys
import urllib.request
import urllib.parse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import config


def settings():
    with contextlib.redirect_stdout(io.StringIO()) as output:
        config.load()
    env = dict(os.environ)
    for assignment in shlex.split(output.getvalue()):
        if assignment == 'export':
            continue
        key, value = assignment.split('=', 1)
        env[key] = value
    return env


def command(args, *, stdout_only=False):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=10)
        return p.returncode == 0, (p.stdout if stdout_only else p.stdout + p.stderr).strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        return False, str(exc)


INSTALL_PAGES = {
    'claude': 'https://code.claude.com/docs/en/setup',
    'codex': 'https://github.com/openai/codex#installing-and-running-codex-cli',
    'agy': 'https://antigravity.google/docs/cli',
    'qwen': 'https://qwenlm.github.io/qwen-code-docs/en/users/quickstart/',
}


def doctor(as_json):
    if not as_json:
        print('Checking tools and enabled workers; each CLI probe can take up to 10 seconds.', flush=True)
    checks = []

    def add(status, name, detail, fix=''):
        checks.append(dict(status=status, name=name, detail=" ".join(str(detail).splitlines()), fix=fix))

    add('PASS' if platform.system() == 'Linux' else 'FAIL', 'OS', platform.system(), 'Use Ubuntu 24.04 or newer, or Ubuntu in WSL2: https://ubuntu.com/desktop/wsl')
    for name, args, minimum in [('bash', ['--version'], (5,)), ('tmux', ['-V'], (3, 3)),
                                ('python3', ['--version'], (3, 11)), ('git', ['--version'], ()),
                                ('flock', ['--version'], ()), ('curl', ['--version'], ())]:
        ok, text = command([name, *args])
        version = re.search(r'(\d+)\.(\d+)', text)
        if minimum:
            ok = ok and bool(version) and tuple(map(int, version.groups())) >= minimum
        add('PASS' if ok else 'FAIL', name, text.splitlines()[0] if text else 'not found',
            f'Run sudo apt update && sudo apt install -y {"util-linux" if name == "flock" else name}; use Ubuntu 24.04 or newer.')
    path = config.config_dir() / 'config.toml'
    try:
        env = settings()
        add('PASS', 'config', str(path) if path.exists() else 'absent; defaults apply')
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        add('FAIL', 'config', str(exc), f'Edit {path}; see https://github.com/johnadrian-work/ai-tiers/blob/main/docs/CONFIG.md.')
        env = None
    if env is not None:
        agents = ['claude', *dict.fromkeys(env['AI_WORKERS'].split())]
        count = env.get('AI_CLAUDE_WORKERS', '0')
        count = int(count) if re.fullmatch('[0-4]', count) else 0
        for agent in agents:
            if agent.startswith('w') and int(agent[1:]) > count:
                continue
            cli = 'claude' if agent.startswith('w') else agent
            if agent == 'qwen' and not env['QWEN_LOCAL_URL']:
                add('SKIP', 'qwen', 'not configured; set [qwen] url')
                continue
            if not shutil.which(cli):
                hint = ('export PATH="$HOME/.local/bin:$PATH"' if cli in ('claude', 'agy') else
                        f'add the {cli} installation directory to PATH')
                add('FAIL', agent, 'CLI not on PATH', f'Install {cli}: {INSTALL_PAGES[cli]}; then {hint}.')
                continue
            ok, version = command([cli, '--version'])
            add('PASS' if ok else 'FAIL', agent + ' version', version, f'Reinstall from {INSTALL_PAGES[cli]}; run {cli} --version.')
            if cli in ('claude', 'codex'):
                ok, detail = command([cli, *(['auth', 'status'] if cli == 'claude' else ['login', 'status'])],
                                     stdout_only=cli == 'claude')
                if cli == 'codex':
                    token = Path(env.get('CODEX_HOME') or Path.home() / '.codex') / 'auth.json'
                    ok = ok and token.is_file() and token.stat().st_size > 0
                if cli == 'claude':
                    # Never expose raw auth output: it can contain account identifiers.
                    try:
                        auth = json.loads(detail)
                    except (ValueError, TypeError):
                        auth = {}
                    if not isinstance(auth, dict):
                        auth = {}
                    ok = ok and auth.get('loggedIn') is True
                    labels = []
                    for key, allowed in (
                        ('authMethod', ('claude.ai', 'api_key', 'console')),
                        ('subscriptionType', ('free', 'pro', 'max', 'team', 'enterprise')),
                    ):
                        value = auth.get(key)
                        if isinstance(value, str) and value in allowed:
                            labels.append(value)
                    detail = 'logged in' if ok else 'not logged in'
                    if ok and labels:
                        detail += ' (' + ', '.join(labels) + ')'
                if cli == 'codex':
                    detail = 'logged in' if ok else 'not logged in'
                fix = f'Run {cli} ' + ('auth login (or run claude, then /login).' if cli == 'claude' else 'login.')
                if (cli == 'claude' and agent.startswith('w') and env['AI_SANDBOX'] == '1'
                        and auth.get('apiKeySource') == 'ANTHROPIC_API_KEY'):
                    ok = False
                    detail = 'ANTHROPIC_API_KEY is stripped from sandboxed workers'
                    fix = 'Run claude auth login (or run claude, then /login) to save a login for w1-w4.'
                add('PASS' if ok else 'FAIL', agent + ' login', detail, fix)
            elif cli == 'agy':
                tokens = [Path.home() / name / 'oauth_creds.json'
                          for name in ('.gemini/antigravity-cli', '.antigravitycli')]
                present = any(p.is_file() and p.stat().st_size > 0 for p in tokens)
                add('WARN' if present else 'FAIL', 'agy login',
                    'token file only, unverified' if present else 'No token file', 'Run agy to log in')
            elif cli == 'qwen':
                try:
                    if urllib.parse.urlsplit(env['QWEN_LOCAL_URL']).scheme not in ('http', 'https'):
                        raise ValueError('qwen.url must use http or https')
                    url = env['QWEN_LOCAL_URL'].rstrip('/') + '/models'
                    with urllib.request.urlopen(url, timeout=5) as response:
                        data = json.load(response)
                    ok = env['QWEN_LOCAL_MODEL'] in [item['id'] for item in data['data']]
                    add('PASS' if ok else 'FAIL', 'qwen model', env['QWEN_LOCAL_MODEL'], f'Run curl -fsS {shlex.quote(url)}; set [qwen] model in {path} to a returned ID.')
                except Exception as exc:
                    add('FAIL', 'qwen models', str(exc), f'Edit {path}: set [qwen] url to your running http(s) OpenAI-compatible server; see https://qwenlm.github.io/qwen-code-docs/en/users/configuration/auth/.')
    if as_json:
        print(json.dumps(checks, indent=2))
    else:
        for item in checks:
            print(f"{item['status']} {item['name']}: {item['detail']}" + (f" Fix: {item['fix']}" if item['status'] == 'FAIL' else ''))
    return int(any(item['status'] == 'FAIL' for item in checks))


def init(non_interactive):
    path = (config.config_dir() / 'config.toml').absolute()
    if any(p.is_symlink() for p in (path, *path.parents)):
        print(f'Refusing symlink in config path: {path}', file=sys.stderr)
        return 1
    if path.exists():
        print(f'Existing file left untouched: {path}. Compare with docs/CONFIG.md using diff -u.')
    else:
        workers = [name for name in ('codex', 'agy', 'qwen') if shutil.which(name)]
        sandbox = True
        if not non_interactive:
            print('Claude Code is the required lead. Workers w1-w4 reuse its installation and login.')
            print('Enable only workers you have installed and configured. Enter means no.')
            workers = [name for name in ('codex', 'agy', 'qwen', 'w1', 'w2', 'w3', 'w4')
                       if input(f'Enable {name}? [y/N] ').strip().lower() in ('y', 'yes')]
            sandbox = input('Keep sandbox on? [Y/n] ').strip().lower() not in ('n', 'no')
        template = ('# ai-tiers configuration. Environment variables take precedence.\n'
                    f'sandbox = {str(sandbox).lower()}\nworkers = {json.dumps(workers)}\n'
                    '# env_file = "/path/to/optional.env"\n# projects_root = "/path/to/projects"\n'
                    '# roles_dir = "/path/to/roles"\n\n[qwen]\n'
                    '# url = "http://localhost:8080/v1"\n# model = "your-model-id"\n\n'
                    '[memory]\nenabled = false\n# command = "aix remember"\n')
        try:
            # Walk from the root using directory descriptors to reject symlink races.
            with contextlib.ExitStack() as stack:
                directory = os.open(path.anchor, os.O_RDONLY | os.O_DIRECTORY)
                stack.callback(os.close, directory)
                for part in path.absolute().parent.parts[1:]:
                    try:
                        os.mkdir(part, mode=0o700, dir_fd=directory)
                    except FileExistsError:
                        pass
                    directory = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
                    stack.callback(os.close, directory)
                fd = os.open(path.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                             0o600, dir_fd=directory)
                with os.fdopen(fd, 'w') as output:
                    output.write(template)
        except FileExistsError:
            if path.is_symlink():
                print(f'Refusing symlink in config path: {path}', file=sys.stderr)
                return 1
            print(f'Existing file left untouched: {path}. Use diff -u to compare.')
        except OSError as exc:
            print(f'Cannot create {path}: {exc}', file=sys.stderr)
            return 1
        else:
            print(f'Created {path}')
            if non_interactive:
                print('Enabled installed worker CLIs: ' + ', '.join(workers) if workers else
                      'No worker CLIs found. No workers enabled; install a worker, then edit workers in config.toml. '
                      'Alternatively, enable w1 to reuse Claude Code.')
                print('Installation does not confirm login or local model readiness. Run ai doctor.')

    print('Next: ai doctor (resolve each FAIL before starting)\ncd <your repo> && ai team')
    return 0


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('doctor').add_argument('--json', action='store_true')
    commands.add_parser('init').add_argument('--non-interactive', action='store_true')
    args = parser.parse_args()
    sys.exit(doctor(args.json) if args.command == 'doctor' else init(args.non_interactive))
