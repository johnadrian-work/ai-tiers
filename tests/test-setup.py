"""Hermetic public-core command regressions; no real authentication or services."""
import http.server
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SetupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.bin = self.home / 'bin'
        self.bin.mkdir()
        self.env = dict(HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / '.config'), PATH=str(self.bin))
        for name, text in [('bash', 'bash 5.3'), ('tmux', 'tmux 3.6'), ('python3', 'Python 3.14'),
                           ('git', 'git 2.50'), ('flock', 'flock 2.41'), ('curl', 'curl 8.0'),
                           ('claude', 'authenticated'), ('codex', 'authenticated'), ('agy', 'agy 1.0'), ('qwen', 'qwen 1.0')]:
            body = f'#!/bin/sh\necho "{text}"\n'
            if name == 'bash':
                body = '#!/bin/sh\nif [ "$1" = --version ]; then echo "bash 5.3"; else exec /bin/bash "$@"; fi\n'
            (self.bin / name).write_text(body)
            (self.bin / name).chmod(0o755)
        (self.bin / 'claude').write_text(
            '#!/bin/sh\nif [ "$1" = --version ]; then echo "claude 1.0"; '
            """else echo '{"loggedIn":true}'; fi\n""")
        codex_token = self.home / '.codex/auth.json'
        codex_token.parent.mkdir()
        codex_token.write_text('{}')
        token = self.home / '.antigravitycli/oauth_creds.json'
        token.parent.mkdir()
        token.write_text('{}')
        self.path = self.home / '.config/ai-tiers/config.toml'

    def run_ai(self, *args, input=None):
        # Invoke Bash and Python by absolute path; the diagnostic PATH contains stubs only.
        import sys
        if args[0] in ('doctor', 'init'):
            command = [sys.executable, '-I', ROOT / 'share/setup.py', *args]
        else:
            command = ['/bin/bash', ROOT / 'bin' / args[0], *args[1:]]
        return subprocess.run(command, env=self.env, input=input, text=True, capture_output=True)

    def config(self, text):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text(text)

    def test_doctor(self):
        self.config('workers = ["codex", "agy"]')
        p = self.run_ai('doctor', '--json')
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertTrue(all(c['status'] in ('PASS', 'WARN') for c in json.loads(p.stdout)))
        (self.bin / 'codex').unlink()
        p = self.run_ai('doctor')
        self.assertEqual(p.returncode, 1)
        self.assertIn('Install codex', p.stdout)

    def test_claude_auth_summary_hides_identifiers(self):
        self.config('workers = ["w1"]')
        self.env['AI_CLAUDE_WORKERS'] = '1'
        auth = dict(loggedIn=True, authMethod='claude.ai', subscriptionType='max',
                    email='private@example.com', orgId='private-org-id',
                    organizationName='Private organization')
        cases = [(json.dumps(auth), 0, 'logged in (claude.ai, max)'),
                 (json.dumps(dict(auth, loggedIn=False)), 0, 'not logged in'),
                 (json.dumps(auth), 1, 'not logged in'),
                 ('private@example.com private-org-id', 1, 'not logged in'),
                 (json.dumps(dict(auth, authMethod='private@example.com',
                                  subscriptionType='private-org-id')), 0, 'logged in'),
                 ('[]', 0, 'not logged in'),
                 ('{}', 0, 'not logged in'),
                 ('invalid JSON', 0, 'not logged in')]
        for raw, code, expected in cases:
            (self.bin / 'claude').write_text(
                '#!/bin/sh\nif [ "$1" = --version ]; then echo "claude 1.0"; '
                "else cat <<'AUTH'\n" + raw + '\nAUTH\nexit ' + str(code) + '\nfi\n')
            # Use an absolute cat path because PATH contains diagnostic stubs only.
            script = self.bin / 'claude'
            script.write_text(script.read_text().replace('else cat ', 'else /bin/cat '))
            for args in (('doctor',), ('doctor', '--json')):
                with self.subTest(raw=raw, args=args):
                    p = self.run_ai(*args)
                    self.assertEqual(p.returncode, int(expected == 'not logged in'), p.stdout)
                    self.assertIn(expected, p.stdout)
                    for secret in ('private@example.com', 'private-org-id', 'Private organization'):
                        self.assertNotIn(secret, p.stdout + p.stderr)

    def test_claude_auth_ignores_stderr_warning(self):
        self.config('workers = ["w1"]')
        (self.bin / 'claude').write_text(
            '''#!/bin/sh\necho '{"loggedIn":true}'\necho "Login expiry notice" >&2\n''')
        p = self.run_ai('doctor', '--json')
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        checks = [c for c in json.loads(p.stdout) if c['name'].endswith(' login')]
        self.assertEqual(len(checks), 2)
        self.assertTrue(all(c['status'] == 'PASS' for c in checks))

    def test_claude_environment_key_does_not_replace_sandboxed_worker_login(self):
        self.env['ANTHROPIC_API_KEY'] = 'test-not-a-real-key'
        (self.bin / 'claude').write_text(
            '''#!/bin/sh\necho '{"loggedIn":true,"apiKeySource":"ANTHROPIC_API_KEY"}'\n''')
        for sandbox in (True, False):
            self.config('workers = ["w1", "w2", "w3", "w4"]\nsandbox = ' + str(sandbox).lower())
            p = self.run_ai('doctor', '--json')
            self.assertEqual(p.returncode, int(sandbox), p.stdout + p.stderr)
            checks = {c['name']: c for c in json.loads(p.stdout)}
            self.assertEqual(checks['claude login']['status'], 'PASS')
            for worker in ('w1', 'w2', 'w3', 'w4'):
                check = checks[worker + ' login']
                self.assertEqual(check['status'], 'FAIL' if sandbox else 'PASS')
                if sandbox:
                    self.assertIn('stripped', check['detail'])
                    self.assertIn('claude auth login', check['fix'])

    def test_init_creation_failure_does_not_claim_enabled_workers(self):
        self.path.parent.parent.mkdir()
        self.path.parent.write_text('not a directory')
        p = self.run_ai('init', '--non-interactive')
        self.assertEqual(p.returncode, 1)
        self.assertIn('Cannot create', p.stderr)
        self.assertNotIn('Enabled installed worker CLIs', p.stdout)
        self.assertNotIn('Run ai doctor', p.stdout)

    def test_codex_auth_summary_hides_identifiers(self):
        self.config('workers = ["codex"]')
        for code in (0, 1):
            (self.bin / 'codex').write_text(
                '#!/bin/sh\nif [ "$1" = --version ]; then echo "codex 1.0"; '
                'else echo "private@example.com private-account-id"; exit ' + str(code) + '; fi\n')
            for args in (('doctor',), ('doctor', '--json')):
                with self.subTest(code=code, args=args):
                    p = self.run_ai(*args)
                    self.assertEqual(p.returncode, code, p.stdout + p.stderr)
                    self.assertIn('not logged in' if code else 'logged in', p.stdout)
                    self.assertNotIn('private@example.com', p.stdout + p.stderr)
                    self.assertNotIn('private-account-id', p.stdout + p.stderr)

    def test_codex_environment_key_does_not_replace_team_auth(self):
        self.config('workers = ["codex"]')
        self.env['OPENAI_API_KEY'] = 'test-not-a-real-key'
        token = self.home / '.codex/auth.json'
        token.unlink()
        for content in (None, ''):
            if content is not None:
                token.write_text(content)
            p = self.run_ai('doctor', '--json')
            self.assertEqual(p.returncode, 1)
            check = next(c for c in json.loads(p.stdout) if c['name'] == 'codex login')
            self.assertEqual(check['status'], 'FAIL')
            self.assertIn('codex login', check['fix'])
        custom = self.home / 'custom-codex'
        custom.mkdir()
        (custom / 'auth.json').write_text('{}')
        self.env['CODEX_HOME'] = str(custom)
        self.assertEqual(self.run_ai('doctor').returncode, 0)

    def test_non_interactive_workers_follow_installed_clis(self):
        for enabled in (['codex', 'agy', 'qwen'], ['codex', 'qwen'], []):
            for name in ('codex', 'agy', 'qwen'):
                if name not in enabled:
                    (self.bin / name).unlink(missing_ok=True)
            self.path.unlink(missing_ok=True)
            p = self.run_ai('init', '--non-interactive')
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn('workers = ' + json.dumps(enabled), self.path.read_text())
            self.assertIn('Run ai doctor', p.stdout)
            if not enabled:
                self.assertIn('No worker CLIs found', p.stdout)

    def test_doctor_system_failure_has_package_command(self):
        self.config('workers = []')
        (self.bin / 'flock').unlink()
        p = self.run_ai('doctor', '--json')
        check = next(c for c in json.loads(p.stdout) if c['name'] == 'flock')
        self.assertEqual(check['status'], 'FAIL')
        self.assertIn('sudo apt install -y util-linux', check['fix'])

    def test_team_help_and_invalid_path_have_no_side_effects(self):
        import sys
        (self.bin / 'python3').unlink()
        (self.bin / 'python3').symlink_to(sys.executable)
        self.env['PATH'] += ':/usr/bin:/bin'
        marker = self.home / 'sourced'
        env_file = self.home / 'keys'
        env_file.write_text(f'/usr/bin/touch {marker}\n')
        self.config(f'env_file = "{env_file}"')
        for script, prefix in (('ai-team', []), ('ai', ['team'])):
            for flag in ('--help', '-h'):
                with self.subTest(script=script, flag=flag):
                    p = self.run_ai(script, *prefix, flag)
                    self.assertEqual(p.returncode, 0, p.stderr)
                    self.assertIn('Usage:', p.stdout)
                    self.assertNotIn('number = toggle', p.stdout)
                    self.assertFalse(marker.exists())
                    self.assertFalse((self.home / '.ai-runs').exists())
        for config_text in (f'env_file = "{env_file}"', 'sandbox = "invalid"'):
            self.config(config_text)
            for script, prefix in (('ai-team', []), ('ai', ['team'])):
                for target in (str(self.home / 'missing'), str(env_file)):
                    p = self.run_ai(script, *prefix, target)
                    self.assertNotEqual(p.returncode, 0)
                    self.assertEqual(p.stderr, f'ai-team: project directory unavailable: {target}\n')
                    self.assertNotIn('number = toggle', p.stdout)
                    self.assertNotIn('invalid config', p.stderr)
                    self.assertFalse(marker.exists())
                    self.assertFalse((self.home / '.ai-runs').exists())

    def test_team_two_directories_have_no_side_effects(self):
        self.env['PATH'] += ':/usr/bin:/bin'
        marker = self.home / 'sourced'
        env_file = self.home / 'keys'
        env_file.write_text(f'/usr/bin/touch {marker}\n')
        self.config(f'env_file = "{env_file}"')
        for script, prefix in (('ai-team', []), ('ai', ['team'])):
            p = self.run_ai(script, *prefix, str(self.home), str(self.home))
            self.assertEqual(p.returncode, 2, p.stderr)
            self.assertIn('expected one project directory', p.stderr)
            self.assertEqual(p.stdout, '')
            self.assertFalse(marker.exists())
            self.assertFalse((self.home / '.ai-runs').exists())

    def test_qwen(self):
        self.config('workers = ["qwen"]')
        p = self.run_ai('doctor')
        self.assertEqual(p.returncode, 0, p.stdout)
        self.assertIn('SKIP qwen: not configured', p.stdout)
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"data":[{"id":"test"}]}')
            def log_message(self, *args):
                pass
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            self.config(f'workers = ["qwen"]\n[qwen]\nurl = "http://127.0.0.1:{server.server_port}"\nmodel = "test"')
            self.assertEqual(self.run_ai('doctor').returncode, 0)
            self.path.write_text(self.path.read_text().replace('"test"', '"missing"'))
            self.assertEqual(self.run_ai('doctor').returncode, 1)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()

    def test_defaults_and_failed_login(self):
        p = self.run_ai('doctor')
        self.assertEqual(p.returncode, 0, p.stdout)
        self.assertIn('defaults apply', p.stdout)
        (self.bin / 'claude').write_text('#!/bin/sh\nexit 1\n')
        p = self.run_ai('doctor')
        self.assertEqual(p.returncode, 1)
        self.assertIn('Run claude auth login', p.stdout)

    def test_invalid_config(self):
        self.config('sandbox = "bad"')
        p = self.run_ai('doctor', '--json')
        self.assertEqual(p.returncode, 1)
        self.assertTrue(any(c['name'] == 'config' and c['status'] == 'FAIL' for c in json.loads(p.stdout)))

    def test_init(self):
        p = self.run_ai('init', '--non-interactive')
        self.assertEqual(p.returncode, 0, p.stderr)
        original = self.path.read_bytes()
        self.assertIn(b'sandbox = true', original)
        self.assertIn('cd <your repo> && ai team', p.stdout)
        p = self.run_ai('init', '--non-interactive')
        self.assertIn('diff', p.stdout)
        self.assertEqual(self.path.read_bytes(), original)
        self.path.unlink()
        p = self.run_ai('init', input='y\nn\nn\nn\nn\nn\nn\nn\n')
        self.assertEqual(p.returncode, 0)
        self.assertIn('sandbox = false', self.path.read_text())

    def test_init_symlinks_and_mode(self):
        for target in (self.home / '.config', self.path.parent, self.path):
            with self.subTest(target=target):
                outside = self.home / 'outside'
                outside.mkdir(exist_ok=True)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.symlink_to(outside)
                self.assertEqual(self.run_ai('init', '--non-interactive').returncode, 1)
                self.assertEqual(list(outside.iterdir()), [])
                target.unlink()
        self.assertEqual(self.run_ai('init', '--non-interactive').returncode, 0)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)

    def test_unknown_workers_and_bad_counts(self):
        marker = self.home / 'executed'
        evil = self.bin / 'evil'
        evil.write_text(f'#!/bin/sh\ntouch {marker}\n')
        evil.chmod(0o755)
        for name in ('evil', 'wbad', 'w9'):
            self.env['AI_WORKERS'] = name
            p = self.run_ai('doctor')
            self.assertEqual(p.returncode, 1, p.stdout)
            self.assertIn('known worker names', p.stdout)
            self.assertFalse(marker.exists())
            self.env.pop('AI_WORKERS')
            self.config(f'workers = ["{name}"]')
            self.assertEqual(self.run_ai('doctor').returncode, 1)
        self.config('workers = ["claude", "w1"]')
        for count in ('', 'bad', '-1', '5'):
            self.env['AI_CLAUDE_WORKERS'] = count
            p = self.run_ai('doctor')
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertNotIn('w1 version', p.stdout)

    def test_qwen_scheme(self):
        for scheme in ('file:///tmp', 'ftp://localhost'):
            self.config(f'workers = ["qwen"]\n[qwen]\nurl = "{scheme}"')
            p = self.run_ai('doctor')
            self.assertEqual(p.returncode, 1)
            self.assertIn('must use http or https', p.stdout)
            self.assertIn('Fix:', p.stdout)

    def test_agy_tokens(self):
        paths = [self.home / name / 'oauth_creds.json'
                 for name in ('.gemini/antigravity-cli', '.antigravitycli')]
        self.config('workers = ["agy"]')
        paths[1].unlink()
        for content in (None, '', '{}'):
            for path in paths:
                if path.exists():
                    path.unlink()
                if content is not None:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(content)
            p = self.run_ai('doctor')
            self.assertEqual(p.returncode, 0 if content else 1, p.stdout)
            self.assertIn('token file only, unverified' if content else 'Run agy to log in', p.stdout)

        for path in paths:
            for other in paths:
                other.unlink(missing_ok=True)
            path.write_text('{}')
            self.assertEqual(self.run_ai('doctor').returncode, 0)

    def test_team_env_and_safe_setup_dispatch(self):
        import shutil
        import sys
        (self.bin / 'python3').unlink()
        (self.bin / 'python3').symlink_to(sys.executable)
        self.env['PATH'] += ':/usr/bin:/bin'
        copy = self.home / 'copy'
        (copy / 'bin').mkdir(parents=True)
        (copy / 'share').mkdir()
        for name in ('config.py', 'config.sh', 'setup.py'):
            shutil.copy(ROOT / 'share' / name, copy / 'share' / name)
        shutil.copy(ROOT / 'bin/ai', copy / 'bin/ai')
        team = copy / 'bin/ai-team'
        team.write_text('#!/bin/sh\nprintf "%s|%s" "$MEMORY_API_URL" "$MEMORY_API_KEY"\n')
        team.chmod(0o755)
        env_file = self.home / 'keys'
        marker = self.home / 'sourced'
        env_file.write_text(f'MEMORY_API_URL=http://memory\nMEMORY_API_KEY=test\n/bin/touch {marker}\n')
        self.config(f'env_file = "{env_file}"\nworkers = []')
        p = subprocess.run(['/bin/bash', copy / 'bin/ai', 'team'], env=self.env, capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout, 'http://memory|test')
        marker.unlink()
        for command in ('doctor', 'init'):
            subprocess.run(['/bin/bash', copy / 'bin/ai', command], env=self.env, capture_output=True)
            self.assertFalse(marker.exists())

    def test_unconfigured_pill_and_no_old_port(self):
        source = (ROOT / 'bin/ai').read_text()
        body = source[source.index('pill() {'):source.index('# Render a tier row')]
        p = subprocess.run(['/bin/bash', '-c', body + '\nDIM=D; GREEN=G; NC=N; pill "not configured; set [qwen] url"'],
                           capture_output=True, text=True)
        self.assertEqual(p.stdout, 'D● not configured; set [qwen] urlN')
        self.assertNotIn('11500', source)

    def test_help(self):
        for name in ('ai-task', 'ai-wait', 'ai-verdict'):
            p = self.run_ai(name, '--help')
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn('Usage:', p.stdout)


if __name__ == '__main__':
    unittest.main()
