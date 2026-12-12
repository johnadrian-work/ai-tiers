#!/usr/bin/env python3
"""Exercise resize invalidation against the real idle pane processes."""
import os
from pathlib import Path
import selectors
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[1]


class PaneRedraw(unittest.TestCase):
    def test_resize_during_frame_is_not_lost(self):
        self.check_resize("--detail")

    def test_plan_resize_during_frame_is_not_lost(self):
        self.check_resize("--plan")

    def test_roster_resize_during_frame_is_not_lost(self):
        self.check_resize("--roster")

    def check_resize(self, mode):
        sleep = shutil.which("sleep")
        self.assertIsNotNone(sleep, "The sleep executable must be available.")
        gate_condition = {
            "--detail": '[ "$1" = -I ] && [ "$2" = - ]',
            "--plan": '[ "$1" = -I ] && [[ "$2" == */phases.py ]] && [ "$3" = plan-frame ]',
            "--roster": '[ "$1" = -I ] && [[ "$2" == */team-render.py ]]',
        }[mode]
        marker = b"prefix z zoom" if mode == "--detail" else b"\x1b[J"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "team.env").write_text("codex=review\n")
            (root / "codex.status").write_text("idle\n")
            (root / "codex.cur").write_text("1 1 0\n")
            (root / "plan.md").write_text("- [~] Review changes\n")
            tools = root / "bin"
            tools.mkdir()
            # Pause a rendering subprocess inside the first frame.
            # This controls signal timing without changing the product script.
            wrapper = tools / "python3"
            wrapper.write_text(
                '#!/bin/bash\n'
                f'if {gate_condition} && [ ! -e "$REDRAW_GATE" ]; then\n'
                '  touch "$REDRAW_GATE"\n'
                '  while [ ! -e "$REDRAW_RELEASE" ]; do sleep 0.01; done\n'
                'fi\n'
                f'exec {shlex.quote(sys.executable)} "$@"\n'
            )
            wrapper.chmod(0o755)
            sleeper = tools / "sleep"
            sleeper.write_text('#!/bin/bash\n[ "$1" != 1 ] || touch "$REDRAW_SETTLED"\nexec ' + shlex.quote(sleep) + ' "$@"\n')
            sleeper.chmod(0o755)
            env = dict(os.environ, HOME=directory, TERM="xterm", COLUMNS="80", LINES="10",
                       PATH=f"{tools}:/usr/bin:/bin", REDRAW_GATE=str(root / "gate"),
                       REDRAW_RELEASE=str(root / "release"), REDRAW_SETTLED=str(root / "settled"))
            for key in ("TMUX", "TMUX_PANE", "AI_THEME"):
                env.pop(key, None)
            process = subprocess.Popen([str(REPO / "bin/ai-pane"), mode, directory],
                                       env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       start_new_session=True)
            output = bytearray()
            selector = selectors.DefaultSelector()
            selector.register(process.stdout, selectors.EVENT_READ)

            def wait_for(predicate):
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    for key, _ in selector.select(0.05):
                        output.extend(os.read(key.fd, 65536))
                    if predicate():
                        return True
                    if process.poll() is not None:
                        break
                return False

            try:
                self.assertTrue(wait_for(lambda: (root / "gate").exists()), "The first frame must reach the gate.")
                if mode == "--detail":
                    self.assertIn("○ idle".encode(), output, "The idle row must precede the verdict count.")
                (root / "release").touch()
                self.assertTrue(wait_for(lambda: output.count(marker) >= 1))
                self.assertTrue(wait_for(lambda: (root / "settled").exists()),
                                "The first frame must commit its cache before the next resize.")
                (root / "gate").unlink()
                (root / "release").unlink()
                frames = output.count(marker)
                process.send_signal(signal.SIGWINCH)
                self.assertTrue(wait_for(lambda: (root / "gate").exists()),
                                "A resize after drawing must start another frame.")
                process.send_signal(signal.SIGWINCH)
                (root / "release").touch()
                self.assertTrue(wait_for(lambda: output.count(marker) >= frames + 2),
                                "A resize during drawing must trigger an additional complete frame.")
                self.assertIsNone(process.poll(), "The pane must remain alive after both resizes.")
            finally:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                process.communicate(timeout=5)
                selector.close()


class DetailRedraw(unittest.TestCase):
    def test_task_published_after_snapshot(self):
        source = (REPO / 'bin/ai-pane').read_text()

        def replace(old, new):
            nonlocal source
            updated = source.replace(old, new)
            self.assertNotEqual(updated, source, f"Missing replacement pattern: {old!r}")
            source = updated

        # Keep the real renderer and signature logic; control only scheduling and tmux.
        replace('BIN="$(dirname "$(readlink -f "$0")")"',
                'BIN="$PANE_TEST_REPO/bin"')
        replace('load_team; focus; agent=$followed', '''load_team
    if [ ! -f "$run/codex.cur" ]; then
      printf '9\\t1\\t0\\n' > "$run/codex.cur"
      printf 'TASK #9 failed (timeout 600s)\\n' > "$run/codex.log"
    fi
    focus; agent=$followed''')
        replace('while :; do\n  if [ "$roster"', '''tmux() {
  case "$*" in
    *session_attached*) echo '1 1 0 1';;
    *'show -wv @team_pin'*) echo codex;;
  esac
}
tick=0
while :; do
  tick=$((tick+1)); [ "$tick" -le 3 ] || break
  if [ "$roster"''')
        replace('sleep 1 & wait $!', ':')
        # Exercise terminal-only acknowledgments while capturing the rendered frame.
        replace('[ -t 1 ]', 'true')
        with tempfile.TemporaryDirectory() as directory:
            run = Path(directory)
            (run / 'team.env').write_text('codex=review\n')
            (run / 'codex.status').write_text('failed\n')
            (run / 'codex.log').touch()
            script = run / 'pane.sh'
            script.write_text(source)
            env = dict(os.environ, HOME=directory, TERM='xterm-256color',
                       COLUMNS='80', LINES='10', PANE_TEST_REPO=str(REPO))
            for key in ('TMUX', 'TMUX_PANE', 'AI_THEME'):
                env.pop(key, None)
            result = subprocess.run(['bash', str(script), '--detail', str(run)],
                                    env=env,
                                    capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('failed · see log', result.stdout)
            self.assertIn('failed · timeout 600s', result.stdout)
            self.assertFalse((run / 'codex.-.seen').exists())
            self.assertTrue((run / 'codex.9.seen').exists())


if __name__ == "__main__":
    unittest.main()
