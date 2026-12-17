"""Plan progress, persisted timers, readable actions, and terminal cell limits."""
import importlib.util
from pathlib import Path
import tempfile
import subprocess
import json
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('phases', ROOT / 'share/phases.py')
phases = importlib.util.module_from_spec(spec)
spec.loader.exec_module(phases)


class PaneContent(unittest.TestCase):
    def test_plan_and_timer(self):
        with tempfile.TemporaryDirectory() as directory:
            plan = Path(directory) / 'plan.md'
            self.assertEqual(phases.plan_progress(directory, 10), (0, 0, 0, None))
            plan.write_text('- [x] Done\n- [X] Also done\n')
            self.assertEqual(phases.plan_progress(directory, 10), (2, 2, 0, None))
            plan.write_text('- [x] Done\n- [~] Active\n- [ ] Pending\n')
            self.assertEqual(phases.plan_progress(directory, 10), (1, 3, 1, 0))
            # Reload the module to simulate a pane restart, rather than reuse memory.
            spec.loader.exec_module(phases)
            self.assertEqual(phases.plan_progress(directory, 262), (1, 3, 1, 252))
            plan.write_text('- [x] Done\n- [x] Active\n- [~] Pending\n')
            self.assertEqual(phases.plan_progress(directory, 300), (2, 3, 0, 0))
            self.assertEqual(phases.plan_progress(directory, 310), (2, 3, 0, 10))

    def test_rendered_numbers_and_narrow_now(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plan = root / 'plan.md'
            for text, counts, filled in (('', '0/0', '0'),
                                         ('- [x] Done\n', '1/1', '16'),
                                         ('- [x] Done\n- [~] Active\n- [ ] Next\n', '1/3', '5')):
                plan.write_text(text)
                output = subprocess.check_output(
                    ['python3', '-I', str(ROOT/'share/phases.py'), 'plan', directory, '16'], text=True)
                self.assertIn('PLAN · ' + counts, output)
                self.assertEqual(output.splitlines()[1], filled)
            (root/'codex.cur').write_text('1 1 0')
            (root/'codex.phases').write_text(json.dumps(dict(
                task='1', time=100, phase='reading', action='cat ' + '界' * 80)) + '\n')
            output = subprocess.check_output(['python3', '-I', str(ROOT/'share/phases.py'),
                'detail', directory, 'codex', 'running', '0', '0', '24', '20'], text=True)
            now = output.split('NOW\n')[1].splitlines()
            self.assertTrue(now[0].endswith('…'))
            self.assertTrue(all(sum(2 if ord(c) > 0x3000 and c != '…' else 1 for c in row) <= 24 for row in now))

    def test_plan_neighbors_and_remaining_count(self):
        import contextlib
        import io
        with tempfile.TemporaryDirectory() as directory:
            plan = Path(directory)/'plan.md'
            for current in range(6):
                plan.write_text(''.join(f'- [{"x" if i < current else "~" if i == current else " "}] Step {i}\n' for i in range(6)))
                for layout in ('classic', 'plan-top', 'focus'):
                    for rows in (3, 4):
                        out = io.StringIO()
                        with contextlib.redirect_stdout(out):
                            phases.plan_frame(directory, 89, rows, layout)
                        header, *body = out.getvalue().splitlines()
                        self.assertIn(f'~{6-current} left', header)
                        self.assertNotIn('PLAN', '\n'.join(body))
                        self.assertIn(f'● Step {current} ← now', body)
                        if current: self.assertIn(f'✓ Step {current-1}', body)
                        if current < 5: self.assertIn(f'○ Step {current+1}', body)
                        self.assertLessEqual(len(body), rows)

    def test_state_colors_in_real_panes(self):
        import os
        import time
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root/'team.env').write_text('codex=review\n')
            (root/'plan.md').write_text('- [x] Previous\n- [~] Current\n- [ ] Next\n')
            (root/'codex.cur').write_text(f'1 {int(time.time())-143} 0\n')
            (root/'codex.log').write_text('exec\ncat README.md\n')
            (root/'codex.phases').write_text(json.dumps(dict(task='1', phase='reading', time=time.time()-143)))
            env = dict(os.environ, HOME=directory, XDG_CONFIG_HOME=directory+'/config',
                       COLUMNS='93', LINES='20', AI_THEME='emerald', AI_LAYOUT='plan-top')
            for key in ('NO_COLOR', 'TMUX', 'TMUX_PANE'): env.pop(key, None)
            colors = subprocess.check_output(['bash', '-c',
                '. "$1/share/theme.sh"; for slot in "$T_OK" "$T_RUN" "$T_HINT" "$T_BAD" "$T_INK"; do ansi "$slot"; printf "\\n"; done',
                'bash', str(ROOT)], env=env, text=True).splitlines()
            ok, run, hint, bad, ink = colors
            def capture(mode):
                import selectors
                import signal
                marker = b'prefix z zoom' if mode == '--detail' else b'\x1b[J'
                process = subprocess.Popen([str(ROOT/'bin/ai-pane'), mode, directory],
                                           env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                           start_new_session=True)
                output = bytearray()
                try:
                    with selectors.DefaultSelector() as selector:
                        selector.register(process.stdout, selectors.EVENT_READ)
                        deadline = time.monotonic() + 10
                        while marker not in output and time.monotonic() < deadline:
                            for key, _ in selector.select(0.05):
                                output.extend(os.read(key.fd, 65536))
                            if process.poll() is not None:
                                break
                    self.assertIn(marker, output, 'The pane must draw a complete frame.')
                    return output.decode()
                finally:
                    os.killpg(process.pid, signal.SIGTERM)
                    process.communicate()
            plan = capture('--plan')
            for token in (ok+'✓ Previous', ink+'\x1b[1m● Current', hint+'○ Next'):
                self.assertIn(token, plan)
            for state, token in [('running', run+'\x1b[1m● reading'), ('failed', bad+'✗ reading')]:
                (root/'codex.status').write_text(state)
                detail = capture('--detail')
                self.assertIn(token, detail)
                self.assertIn(ok+'✓ queued', detail)
                self.assertIn(hint+'○ searching', detail)
            env['NO_COLOR'] = '1'
            plain = capture('--detail')
            self.assertNotIn('\x1b[38;', plain)
            self.assertNotIn('\x1b[1m', plain)

    def test_paths(self):
        for path, expected in (
            ('/project/src/a.py', 'src/a.py'),
            ('/users/example/file', '~/file'),
            ('/opt/tools/file', '/opt/tools/file'),
            ('/' + 'home' + '/other/file', '~/file'),
            ('/project-extra/file', '/project-extra/file'),
        ):
            self.assertEqual(phases.shorten_paths(path, '/project', '/users/example'), expected)

    def test_verbs(self):
        for action, expected in (
            ('cat /project/a.py', 'read  a.py'),
            ('sed -n 1,20p /project/a.py', 'read  a.py'),
            ('rg Cargo.lock', 'search  "Cargo.lock" in repo'),
            ('· step 2 read_file ACTIVE /project/a.py', 'read  a.py'),
            ('· step 3 write_file DONE a.py', 'write  a.py'),
            ('apply_patch patch', 'edit  patch'),
            ('cargo test', 'run  cargo test'),
            ('think compare files', 'think  compare files'),
            ('/bin/bash -lc "cat /project/a.py" in /project', 'read  a.py'),
        ):
            self.assertEqual(phases.readable_action(action, '/project'), expected)

    def test_review_paths(self):
        home = '/' + 'home' + '/alice'
        other = '/' + 'Users' + '/bob'
        for value, expected in (
            ('PATH=/usr/bin:' + home + '/bin', 'PATH=/usr/bin:~/bin'),
            ('PYTHONPATH=' + home + ':' + home + '/lib', 'PYTHONPATH=~:~/lib'),
            ('file://' + home + '/a', 'file://~/a'),
            ('/' + home + '/a', '~/a'),
            ('sed "s,/tmp/a,' + home + '/b,"', 'sed "s,/tmp/a,~/b,"'),
            ('cat ' + other + '/a', 'cat ~/a'),
            ('echo $(cat ' + home + ')', 'echo $(cat ~)'),
            ('~someone/a', '~/a'),
        ):
            self.assertEqual(phases.shorten_paths(value, home + '/proj', home), expected)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / 'John Doe'
            target.mkdir()
            link = root / 'link'
            link.symlink_to(target)
            self.assertEqual(phases.shorten_paths(str(target) + '/a', '/project', str(link)), '~/a')
            self.assertEqual(phases.shorten_paths(str(target) + '/a', '/project', str(target)), '~/a')

    def test_cd_and_marks(self):
        for prefix in ('cd /project && ', 'cd "/project space" && ',
                       'cd "/project space"', "cd '/project space'", 'cd "/project"; '):
            self.assertEqual(phases.readable_action(prefix + 'cat /project/a', '/project'), 'read  a')
            self.assertEqual(phases.readable_action(prefix + 'rg needle', '/project'), 'search  "needle" in repo')
            self.assertEqual(phases.readable_action('· step 3 run_command ACTIVE ' + prefix + 'cat /project/a', '/project'), 'read  a')
            self.assertEqual(phases.readable_action('· step 4 run_command DONE ' + prefix + 'rg needle', '/project'), 'search  "needle" in repo')
        self.assertEqual(phases.readable_action('cd "/project"echo hi', '/project'), 'run  echo hi')
        command = 'for t in tests/a.sh; do bash "$t"; done'
        self.assertEqual(phases.readable_action('cd "/project"' + command, '/project'),
                         'run  for t in tests/a.sh; do bash $t; done')
        self.assertEqual(phases.readable_action('cd "/project"', '/project'), 'run  cd .')
        self.assertEqual(phases.clip_cells('a\ufe0fbcd', 4), 'a\ufe0fbcd')

    def test_concurrent_timing_and_clean_plan(self):
        from concurrent.futures import ThreadPoolExecutor
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root/'plan.md').write_text('\x1b[32m- [x] colored\x1b[0m\n- [~] active\n')
            self.assertEqual(phases.plan_progress(directory, 10), (1, 2, 0, 0))
            def redraw(worker):
                for iteration in range(100):
                    phases.plan_progress(directory, 20, steps=[('~', f'{worker}:{iteration}')])
                    json.loads((root/'.plan-timing.json').read_text())
            with ThreadPoolExecutor(max_workers=4) as pool:
                list(pool.map(redraw, range(4)))
            self.assertEqual(list(root.glob('*.tmp')), [])

    def test_now_height_and_fallback(self):
        import contextlib
        import io
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root/'codex.cur').write_text('1 1 0')
            (root/'codex.log').write_text('plain output\n\n\n\n')
            def render(height):
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    phases.detail(directory, 'codex', 'running', '0', '0', 76, height)
                return output.getvalue()
            (root/'codex.phases').write_text(json.dumps(dict(task='1', time=100, phase='analyzing', action='task started')) + '\n')
            self.assertIn('think  plain output', render(8))
            (root/'codex.phases').write_text('')
            self.assertIn('think  plain output', render(8))
            events = [dict(task='1', time=i+100, phase='reading', action=f'cat file{i}') for i in range(12)]
            events.append(dict(task='1', time=120, phase='analyzing', action='thinking'))
            (root/'codex.phases').write_text(''.join(json.dumps(e) + '\n' for e in events))
            output = render(31)
            self.assertEqual(len(output.split('NOW\n')[1].splitlines()), 8)
            self.assertIn('read  file11', output)
            self.assertNotIn('think', output)
            self.assertIn('NOW', render(8))

    def test_small_plan_and_renderer_failure(self):
        import os
        import contextlib
        import io
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root/'plan.md').write_text('- [x] done\n- [~] active step\n- [ ] next\n')
            for rows, width in ((3, 74), (2, 39)):
                output = io.StringIO()
                with contextlib.redirect_stdout(output): phases.plan_frame(directory, width, rows, 'classic')
                rendered = output.getvalue().splitlines()[1:]
                self.assertEqual(len(rendered), rows)
                self.assertIn('active step', '\n'.join(rendered))
                if rows == 2:
                    self.assertIn('~2 left', output.getvalue().splitlines()[0])
                    self.assertIn('← now', '\n'.join(rendered))
            tools = root/'bin'
            tools.mkdir()
            wrapper = tools/'python3'
            wrapper.write_text('#!/bin/sh\nexit 1\n')
            wrapper.chmod(0o755)
            env = dict(os.environ, PATH=str(tools) + ':' + os.environ['PATH'], COLUMNS='80', LINES='6')
            process = subprocess.Popen([str(ROOT/'bin/ai-pane'), '--plan', directory], env=env,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                process.communicate(timeout=1.5)
                self.fail('The pane exited after a renderer failure')
            except subprocess.TimeoutExpired:
                process.terminate()
                output, error = process.communicate(timeout=5)
                self.assertIn(b'PLAN', output)
                self.assertNotIn(b'unbound variable', error)

    def test_cell_truncation(self):
        self.assertEqual(phases.clip_cells('123456', 4), '123…')
        self.assertEqual(phases.clip_cells('界界界', 4), '界…')
        self.assertEqual(phases.clip_cells('\x1b[31mhello', 4), 'hel…')
        self.assertLessEqual(len(phases.clip_cells('12:34:56  read  ' + 'path/' * 40, 76)), 76)


if __name__ == '__main__':
    unittest.main()
