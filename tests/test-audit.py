#!/usr/bin/env python3
"""2026-12-04 regressions. Isolated HOME; no real transcripts or observations."""
import fcntl
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[1]
AIX = REPO / 'tools/aix/target/debug/aix'


class Audit(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.env = dict(os.environ, HOME=str(self.root), AI_RUN=str(self.root),
                        AI_SELF_IMPROVE='off', QWEN_LOCAL_URL='http://127.0.0.1:9/v1',
                        XDG_CONFIG_HOME=str(self.root / '.config'))
        (self.root / 'team.env').write_text('agy=opus\n')

    def worker(self, body, prompt='test'):
        bindir = self.root / 'bin'
        bindir.mkdir(exist_ok=True)
        stub = bindir / 'qwen'
        stub.write_text('#!/bin/bash\n' + body + '\n')
        stub.chmod(0o755)
        (self.root / 'team.env').write_text('qwen=auto\n')
        self.env['PATH'] = str(bindir) + ':' + os.environ['PATH']
        self.env.setdefault('AI_PROJECT', str(self.root))
        return subprocess.run([str(REPO / 'bin/ai-task'), 'qwen', prompt],
                              env=self.env, capture_output=True, timeout=8)

    def test_queue_timeout(self):
        (self.root / 'team.env').write_text('qwen=auto\n')
        self.env['AI_QUEUE_MAX_WAIT'] = '1'
        self.env['AI_PROJECT'] = str(self.root)
        (self.root / 'qwen.tasks').write_text('1\tstart\t0\n')
        (self.root / 'qwen.status').write_text('running\n')
        with (self.root / 'qwen.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            process = subprocess.Popen([str(REPO / 'bin/ai-task'), 'qwen', 'test'],
                                       env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       start_new_session=True)
            try:
                output, err = process.communicate(timeout=3)
            except subprocess.TimeoutExpired:
                import signal
                os.killpg(process.pid, signal.SIGTERM)
                process.communicate(timeout=4)
                self.fail('queue exceeded AI_QUEUE_MAX_WAIT')
            self.assertEqual(process.returncode, 75)
            self.assertIn(b'queue-timeout', output + err)
        self.assertEqual((self.root / 'qwen.status').read_text().strip(), 'running')
        rows = (self.root / 'qwen.tasks').read_text()
        self.assertIn('2\tfailed\t', rows)
        self.assertIn('queue-timeout', rows)
        self.assertNotIn('1\tfailed', rows)

    def test_queue_invalid_bg(self):
        self.env['AI_QUEUE_MAX_WAIT'] = 'abc'
        result = subprocess.run([str(REPO / 'bin/ai-task'), '--bg', 'agy', 'test'],
                                env=self.env, capture_output=True)
        self.assertEqual(result.returncode, 2)

    def test_queue_background_consumable(self):
        self.env.update(AI_QUEUE_MAX_WAIT='1', AI_PROJECT=str(self.root))
        (self.root / 'agy.status').write_text('running')
        with (self.root / 'agy.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            result = subprocess.run([str(REPO / 'bin/ai-task'), '--bg', 'agy', 'test'],
                                    env=self.env, capture_output=True, timeout=4)
            self.assertEqual(result.returncode, 0)
            result = subprocess.run([str(REPO / 'bin/ai-wait'), 'all', '--checkin', '5'],
                                    env=self.env, capture_output=True, timeout=8)
            self.assertIn(b'queue-timeout', result.stdout)
            self.assertEqual((self.root / 'agy.status').read_text(), 'running')
            self.assertEqual(next((self.root / 'jobs').glob('*/rc')).read_text().strip(), '75')

    def test_quota_false_positive_and_tail(self):
        for body in ('echo "file.py:429 syntax error"; exit 1',
                     'echo "HTTP 429"; for i in {1..25}; do echo ordinary; done; exit 1'):
            result = self.worker(body)
            self.assertEqual(result.returncode, 1)
            self.assertIn('\tfailed\t', (self.root / 'qwen.tasks').read_text().splitlines()[-1])

    def test_agy_quota_verdict(self):
        bindir = self.root / 'bin'
        bindir.mkdir()
        stub = bindir / 'agy'
        stub.write_text('#!/bin/bash\necho "RESOURCE_EXHAUSTED (code 429)" >&2; exit 1\n')
        stub.chmod(0o755)
        self.env.update(PATH=str(bindir) + ':' + os.environ['PATH'], AI_PROJECT=str(self.root))
        result = subprocess.run([str(REPO / 'bin/ai-task'), 'agy', 'test'],
                                env=self.env, capture_output=True, timeout=8)
        self.assertEqual(result.returncode, 1)
        self.assertIn('\tquota\t', (self.root / 'agy.tasks').read_text())
        result = subprocess.run([str(REPO / 'bin/ai-verdict'), 'agy', '1', 'confirmed', 'quota'],
                                env=self.env, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_aix_version(self):
        output = subprocess.run([str(AIX), '--version'], env=self.env,
                                capture_output=True, check=True).stdout
        self.assertEqual(output.strip(), b'aix 0.13.2')

    def test_quota_outcomes_current_output_only(self):
        for message in ('HTTP 429', 'rate limit exceeded', 'quota exceeded',
                        'usage limit reached', 'insufficient_quota'):
            with self.subTest(message=message):
                result = self.worker(f'echo "{message}" >&2; exit 1')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('\tquota\t', (self.root / 'qwen.tasks').read_text().splitlines()[-1])
        result = self.worker('echo ordinary-failure >&2; exit 1', prompt='quota 429')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('\tfailed\t', (self.root / 'qwen.tasks').read_text().splitlines()[-1])
        self.worker('echo quota; exit 0')
        self.assertIn('\tdone\t', (self.root / 'qwen.tasks').read_text().splitlines()[-1])

    def test_quota_stats_preserve_precision(self):
        run = self.root / 'runs/project/run'
        run.mkdir(parents=True)
        (run / 'w1.tasks').write_text('1\tstart\t0\topus\n1\tquota\t0\n'
                                    '2\tstart\t0\topus\n2\tfailed\t0\n')
        (run / 'verdicts.jsonl').write_text(json.dumps(
            dict(agent='w1', task=1, verdict='partial')) + '\n')
        self.env['AI_RUNS_DIR'] = str(self.root / 'runs')
        import runpy
        old = os.environ.get('AI_RUNS_DIR')
        os.environ['AI_RUNS_DIR'] = self.env['AI_RUNS_DIR']
        try:
            module = runpy.run_path(str(REPO / 'bin/ai-stats'))
        finally:
            if old is None:
                del os.environ['AI_RUNS_DIR']
            else:
                os.environ['AI_RUNS_DIR'] = old
        stats, _ = module['collect']('project')
        for agent in ('w1', 'w1/opus'):
            self.assertEqual(stats[agent]['quota'], 1)
            self.assertEqual(stats[agent]['failed'], 1)
            self.assertEqual(module['rate'](stats[agent]), (1, 0.5))
        for args in ([], ['--for-orchestrator', 'project']):
            output = subprocess.run([str(REPO / 'bin/ai-stats'), *args], env=self.env,
                                    capture_output=True, check=True).stdout
            self.assertIn(b'quota', output)

    def test_guard_detects_second_dirty_edit(self):
        project = self.root / 'project'
        project.mkdir()
        self.env['AI_PROJECT'] = str(project)
        subprocess.run(['git', 'init', '-q', str(project)], check=True)
        path = project / 'dirty file.txt'
        path.write_text('base')
        subprocess.run(['git', '-C', str(project), 'add', '.'], check=True)
        subprocess.run(['git', '-C', str(project), '-c', 'user.name=test',
                        '-c', 'user.email=test@example.com', 'commit', '-qm', 'base'], check=True)
        path.write_text('first edit')
        subdir = project / 'subdir'
        subdir.mkdir()
        self.env['AI_PROJECT'] = str(subdir)
        result = self.worker("printf 'second edit' > '../dirty file.txt'; echo ok")
        self.assertEqual(result.returncode, 0)
        self.assertIn(b'WARNING: working tree changed', result.stdout)

    def job(self):
        job = self.root / 'jobs/agy.1'
        job.mkdir(parents=True)
        (job / 'rc').write_text('0\n')
        return job

    def wait_command(self):
        return ['python3', '-I', str(REPO / 'share/ai-background.py'),
                'wait', 'all', '--checkin', '1']

    def test_unreadable_result_is_retryable(self):
        job = self.job()
        (job / 'result').mkdir()  # EISDIR, including when tests run as root.
        first = subprocess.run(self.wait_command(), env=self.env, capture_output=True)
        self.assertNotEqual(first.returncode, 0)
        self.assertFalse((job / 'reported').exists())
        (job / 'result').rmdir()
        (job / 'result').write_text('answer\n')
        retry = subprocess.run(self.wait_command(), env=self.env, capture_output=True)
        self.assertEqual((retry.returncode, retry.stdout), (0, b'answer\n'))

    def test_report_lock_respects_checkin(self):
        job = self.job()
        (job / 'result').write_text('answer\n')
        with (job / 'report.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            process = subprocess.Popen(self.wait_command(), env=self.env,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                stdout, _ = process.communicate(timeout=2.5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate()
                self.fail('report.lock exceeded --checkin')
        self.assertEqual(process.returncode, 3)
        self.assertIn(b'in progress:', stdout)
        self.assertFalse((job / 'reported').exists())
        self.assertEqual(subprocess.run(self.wait_command(), env=self.env,
                                       capture_output=True).returncode, 0)

    def test_verdict_serializes_dedup_and_observation(self):
        (self.root / 'agy.tasks').write_text('1\tstart\t0\topus\n1\tdone\t0\n')
        engine = self.root / 'observe.py'
        engine.write_text('from pathlib import Path\n'
                          f'with Path({str(self.root / "observations")!r}).open("a") as f: f.write("record\\n")\n')
        self.env['AI_SELF_IMPROVE'] = str(engine)
        self.env['AI_PROJECT'] = str(self.root)
        command = [str(REPO / 'bin/ai-verdict'), 'agy', '1', 'rejected', 'claim']
        with (self.root / 'verdict.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            processes = [subprocess.Popen(command, env=self.env, stdout=subprocess.PIPE,
                                          stderr=subprocess.PIPE) for _ in range(12)]
            try:
                time.sleep(0.6)
                premature = (self.root / 'verdicts.jsonl').exists()
            finally:
                fcntl.flock(lock, fcntl.LOCK_UN)
                for process in processes:
                    process.communicate(timeout=10)
        self.assertFalse(premature, 'verdict appended outside common lock')
        self.assertTrue(all(p.returncode == 0 for p in processes))
        self.assertEqual(len((self.root / 'verdicts.jsonl').read_text().splitlines()), 1)
        self.assertEqual(len((self.root / 'agy.log').read_text().splitlines()), 1)
        self.assertEqual((self.root / 'observations').read_text(), 'record\n')

    def start(self, identity, pid, tty):
        subprocess.run([str(AIX), 'session', 'start', '--id', identity, '--tier', 'T1',
                        '--agent', 'claude', '--cwd', str(self.root), '--tty', tty,
                        *(['--pid', str(pid)] if pid is not None else [])],
                       env=self.env, check=True, capture_output=True)

    def test_sessions_preserve_live_tty_peers(self):
        child = subprocess.Popen(['sleep', '30'])
        self.addCleanup(child.wait)
        self.addCleanup(child.terminate)
        for tty in ('unknown', '/dev/pts/42'):
            self.start(tty + 'old', child.pid, tty)
            self.start(tty + 'no-pid', None, tty)
            self.start(tty + 'new', os.getpid(), tty)
        db = sqlite3.connect(self.root / '.local/share/ai-tiers/history.db')
        self.addCleanup(db.close)
        states = dict(db.execute('SELECT id, status FROM sessions'))
        self.assertTrue(all(s == 'active' for s in states.values()), states)
        self.start('replacement', os.getpid(), 'unknown')
        self.assertEqual(db.execute("SELECT status FROM sessions WHERE id='unknownnew'").fetchone()[0], 'completed')
        child.terminate()
        child.wait()
        self.start('after-death', None, 'unknown')
        self.assertEqual(db.execute("SELECT status FROM sessions WHERE id='unknownold'").fetchone()[0], 'completed')

    def test_tokens_filter_event_timestamp(self):
        directory = self.root / '.claude/projects/project'
        directory.mkdir(parents=True)
        now = time.time()
        import datetime
        def event(timestamp, output):
            return json.dumps({'timestamp': timestamp, 'message': {'usage': {'output_tokens': output}}})
        recent = datetime.datetime.fromtimestamp(now, datetime.timezone.utc).isoformat()
        (directory / 'mixed.jsonl').write_text('\n'.join([
            event('2000-01-01T00:00:00Z', 100), event(recent, 7),
            event('invalid', 200), event(None, 400)]))
        def tokens(days):
            result = subprocess.run([str(AIX), 'tokens', '--json', '--days', str(days)],
                                    env=self.env, capture_output=True, check=True)
            return json.loads(result.stdout)['total']
        self.assertEqual(tokens(1)['output'], 7)
        self.assertEqual(tokens(0)['output'], 707)
        self.assertEqual(tokens(1)['files'], 1)

    def test_install_replaces_directory_symlink(self):
        target = self.root / '.local/bin'
        target.mkdir(parents=True)
        old = self.root / 'old-dir'
        old.mkdir()
        (target / 'ai').symlink_to(old, target_is_directory=True)
        subprocess.run(['bash', str(REPO / 'install.sh')], env=self.env,
                       check=True, capture_output=True)
        self.assertEqual((target / 'ai').resolve(), REPO / 'bin/ai')
        self.assertEqual(list(old.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
