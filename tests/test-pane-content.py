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

    def test_paths(self):
        for path, expected in (
            ('/project/src/a.py', 'src/a.py'),
            ('/users/example/file', '~/file'),
            ('/opt/tools/file', '/opt/tools/file'),
            ('/home/other/file', '~/file'),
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

    def test_cell_truncation(self):
        self.assertEqual(phases.clip_cells('123456', 4), '123…')
        self.assertEqual(phases.clip_cells('界界界', 4), '界…')
        self.assertEqual(phases.clip_cells('\x1b[31mhello', 4), 'hel…')
        self.assertLessEqual(len(phases.clip_cells('12:34:56  read  ' + 'path/' * 40, 76)), 76)


if __name__ == '__main__':
    unittest.main()
