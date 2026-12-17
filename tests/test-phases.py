"""Visible phases: real AGY fixture, sanitizer, classification, wire contract and hooks."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest import mock
import contextlib
import io

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('phases', ROOT / 'share/phases.py')
phases = importlib.util.module_from_spec(spec)
spec.loader.exec_module(phases)


class Phases(unittest.TestCase):
    def test_crash_message_counts_and_color_reset(self):
        for count in (0, 1, 2):
            for no_color in ('', '1'):
                with tempfile.TemporaryDirectory() as tmp:
                    run = Path(tmp)
                    binary = run/'bin'
                    binary.mkdir()
                    (binary/'tmux').write_text('#!/bin/sh\ncase "$*" in *pane_width*) echo 120;; *window_zoomed_flag*) echo 0;; esac\n')
                    (binary/'tmux').chmod(0o755)
                    for i in range(count):
                        (run/f'w{i}.status').write_text('running')
                    (run/'claude.error').write_text('API error: overloaded')
                    env = dict(os.environ, PATH=str(binary)+':'+os.environ['PATH'],
                               TMUX_PANE='%1', NO_COLOR=no_color)
                    result = subprocess.run(['bash', ROOT/'share/crash-screen.sh', run, '3'],
                                            input='\n', env=env, text=True, capture_output=True, check=True).stdout
                    self.assertIn(f"{count} {'helper' if count == 1 else 'helpers'} still running", result)
                    self.assertIn('Enter close session    r restart', result)
                    self.assertIn('API error: overloaded', result)
                    if no_color:
                        self.assertNotIn('\x1b', result)
                    else:
                        ink = subprocess.check_output(['bash', '-c', '. "$1"; ansi "$T_INK"',
                                                       '_', str(ROOT/'share/theme.sh')], text=True)
                        self.assertIn('rc=3\x1b[0m\n'+ink+'API error: overloaded', result)

    def test_stop_failure_and_crash_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            run = Path(tmp)
            binary = run / 'bin'
            binary.mkdir()
            (binary / 'tmux').write_text('#!/bin/sh\ncase "$*" in *pane_width*) echo 120;; *window_zoomed_flag*) echo 1:0;; *capture-pane*) echo "captured failure";; *resize-pane*) exit 99;; esac\n')
            (binary / 'tmux').chmod(0o755)
            env = dict(os.environ, PATH=str(binary)+':'+os.environ['PATH'],
                       TMUX_PANE='%1', AI_RUN=str(run), NO_COLOR='1')
            for payload, expected in (({'error': None, 'message': 'rate limit'}, 'rate limit'), ({'error': '   '}, ''), ({}, ''), ([], '')):
                subprocess.run([ROOT/'bin/ai-claude-state', 'StopFailure'], input=json.dumps(payload),
                               text=True, env=env, check=True, capture_output=True)
                self.assertEqual((run/'claude.error').read_text(), expected+'\n')
            (run/'jobs/codex.1').mkdir(parents=True)
            (run/'codex.status').write_text('running')
            (run/'agy.status').write_text('stalled')
            result = subprocess.run(['bash', ROOT/'share/crash-screen.sh', run, '3'],
                                    input='R', env=env, text=True, capture_output=True)
            self.assertEqual(result.returncode, 10)
            self.assertIn('2 helpers still running', result.stdout)
            self.assertIn('captured failure', result.stdout)
            self.assertEqual((run/'claude.restarts').read_text(), '1\n')
            self.assertEqual((run/'claude.status').read_text(), 'running\n')
            # Keep stdin open after the arrow so EOF cannot masquerade as Enter.
            process = subprocess.Popen(['bash', ROOT/'share/crash-screen.sh', run, '3'],
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       text=True, env=env)
            process.stdin.write('\x1b[A')
            process.stdin.flush()
            time.sleep(.15)
            self.assertIsNone(process.poll())
            output, error = process.communicate('\n', timeout=5)
            self.assertEqual(process.returncode, 0, error)
            self.assertNotIn('\x1b', output)

    def test_crash_preserves_sibling_zoom(self):
        import uuid
        socket = 'crash-test-' + uuid.uuid4().hex
        with tempfile.TemporaryDirectory() as tmp:
            run = Path(tmp)
            def tm(*args):
                return subprocess.check_output(['tmux', '-L', socket, *args], text=True).strip()
            try:
                pane = tm('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'crash')
                sibling = tm('split-window', '-P', '-F', '#{pane_id}', '-t', pane)
                tm('resize-pane', '-Z', '-t', sibling)
                env = dict(os.environ, TMUX=tm('display', '-p', '#{socket_path}')+',0,0', TMUX_PANE=pane)
                subprocess.run(['bash', ROOT/'share/crash-screen.sh', run, '3'],
                               input='\n', text=True, capture_output=True, env=env, check=True)
                self.assertEqual(tm('display', '-p', '-t', sibling, '#{window_zoomed_flag}:#{pane_active}'), '1:1')
            finally:
                subprocess.run(['tmux', '-L', socket, 'kill-server'], capture_output=True)

    def test_one_row_plan_shows_current_step(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp)/'plan.md').write_text('- [x] Previous\n- [~] Current\n- [ ] Next\n')
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                phases.plan_frame(tmp, 80, 1, 'classic')
            self.assertIn('● Current ← now', out.getvalue())
            self.assertNotIn('Previous', out.getvalue())

    def test_classification(self):
        for line, expected in (
            ('/bin/bash -lc "cat README.md" in /repo', 'reading'),
            ('sed -n 1,20p file', 'reading'), ('head file', 'reading'),
            ('rg needle .', 'searching'), ('find .', 'searching'),
            ('apply_patch patch', 'editing'), ('cargo test', 'testing'),
            ('pytest -q', 'testing'), ('npm test', 'testing'),
            ('tests/test-team.sh', 'testing'),
            ('· step 2 read_file ACTIVE README.md', 'reading'),
            ('· step 3 run_command ACTIVE cargo test', 'testing'),
            ('· step 1 agent_response DONE', 'analyzing'),
            *[(f'{tool} file', 'reading') for tool in ('read_file', 'view_file', 'list_dir')],
            *[(f'{tool} file', 'editing') for tool in ('write_file', 'edit_file')],
            ('unknown future output', 'analyzing')):
            with self.subTest(line=line): self.assertEqual(phases.phase_of(line), expected)
        self.assertEqual(subprocess.check_output([ROOT/'bin/ai-pane', '--phase', 'unknown'], text=True).strip(), 'analyzing')

    def test_directory_and_home_review_repros(self):
        home = '/' + 'home' + '/alice'
        for command, expected in (
            ('cd /project;pytest;echo done', 'run  pytest;echo done'),
            ('cd /project&&pytest&&echo done', 'run  pytest&&echo done'),
            ('cd "' + home + '"/proj && cat a', 'read  a'),
            ('cd "/project" || echo fail', 'run  cd /project || echo fail'),
            ('cd "/project" &&', 'run  cd /project &&'),
            ('cd "/project" ;', 'run  cd /project ;'),
            ('echo ' + home + '&&echo hi', 'run  echo ~&&echo hi'),
            ('echo ' + home + '#tag', 'run  echo ~#tag'),
            ('ls ~alice', 'read  ~'),
            ('PATH=~alice:/usr/bin', 'run  PATH=~:/usr/bin'),
            ('git -C' + home + '/proj status', 'run  git -C. status'),
            ('echo -o' + home + '/secret', 'run  echo -o~/secret'),
            ('cd "' + home + '/proj"echo foo"' + home + '/secret"',
             'run  echo foo~/secret'),
        ):
            with self.subTest(command=command):
                self.assertEqual(phases.readable_action(command, home + '/proj', home), expected)
        for command in ('cd /project&&', 'cd /project;', 'cd "/project" &&',
                        'cd "/project" ;', 'cd "/project" || echo fail'):
            self.assertEqual(phases.strip_cd(command), command)
        for delimiter in '& # { }'.split():
            self.assertEqual(phases.shorten_paths(home + delimiter + 'text', '/project', home),
                             '~' + delimiter + 'text')
            self.assertEqual(phases.shorten_paths('~alice' + delimiter + 'text', '/project', home),
                             '~' + delimiter + 'text')
        for command, expected in (('cat README.md', 'reading'), ('rg needle', 'searching'),
                                  ('pytest -q', 'testing'), ('cargo test', 'testing')):
            for wrapper in ('cd "/project"', 'cd /project&&', 'cd /project;'):
                with self.subTest(command=command, wrapper=wrapper):
                    self.assertEqual(phases.phase_of('· step 3 run_command ACTIVE ' + wrapper + command),
                                     expected)

    def test_review_regressions(self):
        for text, expected in [('cat tests/x.py', 'reading'), ('cat /web/config', 'reading'),
                ('echo /web/config', 'analyzing'), ('· step 1 read_file DONE tests/x.py', 'reading'),
                *[(f'· step 1 {tool} ACTIVE tests/x.py', 'editing') for tool in
                  ('write_file', 'edit_file', 'replace_file', 'write_to_file')]]:
            self.assertEqual(phases.phase_of(text), expected)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/'codex.cur').write_text('1 1 bad')
            (root/'codex.log').write_text('old task\n')
            for raw in (b'\xff\xfe', *[json.dumps(dict(task='1', phase='reading', time=t)).encode()
                    for t in (float('nan'), float('inf'), True)]):
                (root/'codex.phases').write_bytes(raw)
                self.assertEqual(phases.read_events(tmp, 'codex'), [])
                self.assertEqual(phases.current(tmp, 'codex', 'running', 'bad'), 'analyzing')
            (root/'codex.cur').write_bytes(b'\xff\xfe')
            self.assertEqual(phases.read_events(tmp, 'codex'), [])
            (root/'codex.cur').write_text('1 1 0')
            (root/'codex.phases').write_text(json.dumps(dict(task='1', time=1, phase='editing', action='OLD')))
            out = io.StringIO()
            with contextlib.redirect_stdout(out): phases.detail(tmp, 'codex', 'queued', 'bad', '0', '50', '20')
            self.assertNotIn('OLD', out.getvalue())
            self.assertNotIn('NOW', out.getvalue())
            (root/'codex.phases').write_text('')
            (root/'codex.log').write_text('· step 1 read_file ACTIVE README\n· step 1 read_file DONE README\n')
            out = io.StringIO()
            with contextlib.redirect_stdout(out): phases.detail(tmp, 'codex', 'running', '0', '0', '80', '20')
            self.assertEqual(out.getvalue().count('README'), 1)
            (root/'codex.log').write_text('exec\ncat A\nexec\ncat B\nexec\ncat A\n')
            out = io.StringIO()
            with contextlib.redirect_stdout(out): phases.detail(tmp, 'codex', 'running', '0', '0', '80', '20')
            self.assertEqual(out.getvalue().count('read  A'), 2)


    def test_frame_counts_and_queued_reset(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/'codex.cur').write_text('1 1 0')
            (root/'codex.log').write_text('exec\nread_file old\n')
            for state, count in [('running', '1 tool'), ('queued', ''), ('idle', '')]:
                out = subprocess.check_output(['python3', '-I', str(ROOT/'share/phases.py'),
                    'frame', tmp, 'codex', state, '0', '0', '49', '20'], text=True).splitlines()
                self.assertEqual(out[0], count)
                self.assertIn('—' if state == 'idle' else '● ' + ('reading' if state == 'running' else 'queued'), '\n'.join(out[1:]))
                if state != 'running': self.assertNotIn('old', '\n'.join(out))

    def test_failed_phase_and_duration_chips(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/'codex.cur').write_text('1 1 0')
            (root/'codex.log').write_text('exec\ncat README.md\n')
            (root/'codex.status').write_text('failed')
            (root/'codex.phases').write_text(json.dumps(dict(task='1', time=100, phase='reading')))
            os.utime(root/'codex.status', (243, 243))
            for height in (8, 20):
                out = io.StringIO()
                with contextlib.redirect_stdout(out):
                    phases.detail(tmp, 'codex', 'failed', '0', '0', '89', str(height))
                self.assertIn('✗ reading 2m23s', out.getvalue())
                self.assertNotIn('●', out.getvalue())
                self.assertNotIn('143s', out.getvalue())
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                phases.detail(tmp, 'codex', 'running', '0', '0', '89', '20')
            strip = out.getvalue().split('NOW')[0].strip().splitlines()
            self.assertTrue(all(' · ' in row for row in strip), strip)
            (root/'codex.phases').unlink()
            self.assertEqual(phases.current(tmp, 'codex', 'failed'), 'reading')
            self.assertEqual(phases.current(tmp, 'codex', 'idle'), '—')

    def test_selection_preserves_state_glyph(self):
        with tempfile.TemporaryDirectory() as tmp:
            for rows in ('1', '8'):
                for state, glyph in [('running', '●'), ('stalled', '!'), ('queued', '…'), ('idle', '○'), ('done', '✓'), ('failed', '✗')]:
                    args = ['python3', '-I', str(ROOT/'share/team-render.py'), tmp,
                            '100', rows, '100', 'codex', '', '0'] + ['']*6
                    row = ['codex', state, '1', '90', '95', '0', 'review', '-', '0', 'reading']
                    out = subprocess.check_output(args, input='\t'.join(row)+'\n', text=True)
                    self.assertIn('▸ ' + glyph + ' codex', out)

    def test_real_agy_fixture(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = subprocess.check_output([ROOT/'bin/ai-agy-stream', tmp+'/answer', tmp+'/session'], input=(ROOT/'tests/fixtures/agy-stream.jsonl').read_bytes()).decode()
        self.assertIn('· step 2 read_file ACTIVE README.md', out)
        self.assertIn('· step 3 run_command DONE ls -la && ls -la ..', out)
        self.assertNotIn('· pas', out)

    def test_target_controls(self):
        row = dict(step_update=dict(step_index=1, step_type='tool', state='ACTIVE', tool_name='read_file', tool_info=dict(parameters=dict(Path='before\x1b[2Jafter\x1b]52;c;secret\x07\r\n\t\u009b'))))
        with tempfile.TemporaryDirectory() as tmp:
            out = subprocess.check_output([ROOT/'bin/ai-agy-stream', tmp+'/a', tmp+'/s'], input=json.dumps(row).encode()).decode()
        self.assertEqual(out, '· step 1 read_file ACTIVE beforeafter\n')

    def test_all_step_fields_clean_and_search_targets(self):
        for field in ('query', 'Pattern'):
            row = dict(step_update=dict(step_index='1\x1b[2J', tool_name='web\n', state='ACTIVE\r',
                tool_info=dict(parameters={field: 'needle\x1b]52;c;secret\x07'})))
            with tempfile.TemporaryDirectory() as tmp:
                out = subprocess.check_output([ROOT/'bin/ai-agy-stream', tmp+'/a', tmp+'/s'], input=json.dumps(row).encode()).decode()
            self.assertEqual(out, '· step 1 web ACTIVE needle\n')

    def test_protocol(self):
        with tempfile.TemporaryDirectory() as tmp:
            args = ['python3', '-I', str(ROOT/'share/team-render.py'), tmp, '160', '8', '100', '', '', '0'] + ['']*6
            row = ['codex', 'running', '1', '90', '0', '0', 'review', 'model', '0', 'reading']
            out = subprocess.check_output(args, input=('\t'.join(row)+'\n').encode()).decode()
            self.assertIn('PHASE', out)
            self.assertIn('reading', out)
            for width in (53, 78, 79, 85, 86, 89):
                args[4] = str(width)
                narrow = subprocess.check_output(args, input=('\t'.join(row)+'\n').encode()).decode()
                self.assertIn('reading', narrow)
                self.assertEqual('MODEL' in narrow, width >= 86)
                self.assertEqual('PHASE' in narrow, width >= 79)
            for invalid in (row[:-1], row+['extra']):
                out = subprocess.check_output(args, input=('\t'.join(invalid)+'\n').encode()).decode()
                self.assertNotIn('codex', out)
            self.assertIn('PHASE[$a]:-analyzing', (ROOT/'bin/ai-pane').read_text())

    def test_observer_timing_and_reset(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/'codex.log').write_text('exec\ncat README.md\n')
            (root/'codex.cur').write_text('1\t1\t0\n')
            proc = subprocess.Popen(['python3', '-I', str(ROOT/'share/phases.py'), 'watch', tmp, 'codex', '0', str(os.getpid()), '1'])
            try:
                for _ in range(100):
                    if len(phases.read_events(tmp, 'codex')) >= 2: break
                    time.sleep(.02)
                self.assertEqual(phases.current(tmp, 'codex', 'running'), 'reading')
                time.sleep(.1)
                with (root/'codex.log').open('a') as f: f.write('exec\ncargo test\n')
                time.sleep(.15)
            finally:
                proc.terminate(); proc.wait(timeout=3)
            events = phases.read_events(tmp, 'codex')
            self.assertEqual([x['phase'] for x in events], ['analyzing', 'reading', 'testing'])
            self.assertGreater(events[2]['time'], events[1]['time'])
            (root/'codex.cur').write_text('2\t2\t0\n')
            self.assertEqual(phases.read_events(tmp, 'codex'), [])
            # Repeated phases accumulate once; rendering never writes the ledger.
            (root/'codex.phases').write_text(''.join(json.dumps(dict(task='2', time=t, phase=p, action='observed'))+'\n' for t,p in [(10,'reading'), (12,'testing'), (15,'reading')]))
            before = (root/'codex.phases').read_bytes()
            output = io.StringIO()
            with mock.patch.object(phases.time, 'time', return_value=20), contextlib.redirect_stdout(output):
                phases.detail(tmp, 'codex', 'running', '0', '1', '120', '20')
            self.assertIn('reading 7s', output.getvalue())
            self.assertIn('testing 3s', output.getvalue())
            self.assertEqual((root/'codex.phases').read_bytes(), before)

    def test_orchestrator_hooks_and_saved_mode(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, AI_RUN=tmp, HOME=tmp, XDG_CONFIG_HOME=tmp + '/config', TMUX='', TMUX_PANE='')
            for command, phase in [('ai-task --bg codex task', 'dispatch'), ('ai-wait all', 'wait'), ('ai-verdict codex 1 confirmed x y', 'verdict'), ('git cherry-pick abc', 'integrate'), ('echo \"ai-task git apply ai-wait ai-verdict\"', 'integrate'), ('printf %s \"ai-task\"', 'integrate'), ('echo \";\" ai-task', 'integrate'), ('echo hello; ai-task codex task', 'dispatch'), ('echo hello\nai-wait all', 'wait'), ('echo \"say \\\"; ai-task codex task\\\"\"', 'wait'), ('echo hi # ai-verdict; ai-task codex task', 'wait')]:
                subprocess.run([ROOT/'bin/ai-claude-state', 'PreToolUse'], input=json.dumps(dict(tool_input=dict(command=command))).encode(), env=env, check=True)
                self.assertEqual((Path(tmp)/'claude.phase').read_text().strip(), phase)
            subprocess.run([ROOT/'bin/ai-claude-state', 'PreToolUse'], input=b'broken', env=env, check=True)
            self.assertEqual((Path(tmp)/'claude.phase').read_text().strip(), 'wait')
            for event, phase in [('UserPromptSubmit', 'plan'), ('Stop', 'waiting')]:
                subprocess.run([ROOT/'bin/ai-claude-state', event], input=b'{}', env=env, stdout=subprocess.PIPE, check=True)
                self.assertEqual((Path(tmp)/'claude.phase').read_text().strip(), phase)
            # Unset must read the persisted value; explicit environment wins.
            (Path(tmp)/'team.env').write_text('AI_SANDBOX=2\n')
            env.pop('AI_SANDBOX', None)
            inherited = subprocess.run([ROOT/'bin/ai-task', 'unknown', 'task'], env=env, capture_output=True)
            self.assertIn(b'AI_SANDBOX must', inherited.stderr)
            overridden = subprocess.run([ROOT/'bin/ai-task', 'unknown', 'task'], env=dict(env, AI_SANDBOX='1'), capture_output=True)
            self.assertIn(b'unknown agent', overridden.stderr)



if __name__ == '__main__': unittest.main()
