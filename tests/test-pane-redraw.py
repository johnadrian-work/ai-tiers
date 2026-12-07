#!/usr/bin/env python3
"""Exercise resize invalidation against the real idle DETAIL pane process."""
import os
from pathlib import Path
import selectors
import signal
import subprocess
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[1]


class DetailRedraw(unittest.TestCase):
    def test_resize_during_frame_is_not_lost(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "team.env").write_text("codex=review\n")
            (root / "codex.status").write_text("idle\n")
            tools = root / "bin"
            tools.mkdir()
            # Pause the first verdict count, after the idle row has been drawn.
            # This controls signal timing without changing the product script.
            wrapper = tools / "python3"
            wrapper.write_text(
                '#!/bin/bash\n'
                'if [ "$1" = -I ] && [ "$2" = - ] && [ ! -e "$REDRAW_GATE" ]; then\n'
                '  touch "$REDRAW_GATE"\n'
                '  while [ ! -e "$REDRAW_RELEASE" ]; do sleep 0.01; done\n'
                'fi\n'
                'exec /usr/bin/python3 "$@"\n'
            )
            wrapper.chmod(0o755)
            sleeper = tools / "sleep"
            sleeper.write_text('#!/bin/bash\n[ "$1" != 1 ] || touch "$REDRAW_SETTLED"\nexec /usr/bin/sleep "$@"\n')
            sleeper.chmod(0o755)
            env = dict(os.environ, HOME=directory, TERM="xterm", COLUMNS="80", LINES="10",
                       PATH=f"{tools}:/usr/bin:/bin", REDRAW_GATE=str(root / "gate"),
                       REDRAW_RELEASE=str(root / "release"), REDRAW_SETTLED=str(root / "settled"))
            for key in ("TMUX", "TMUX_PANE", "AI_THEME"):
                env.pop(key, None)
            process = subprocess.Popen([str(REPO / "bin/ai-pane"), "--detail", directory],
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
                self.assertIn("○ idle".encode(), output, "The idle row must precede the verdict count.")
                (root / "release").touch()
                self.assertTrue(wait_for(lambda: output.count(b"prefix z zoom") >= 1))
                self.assertTrue(wait_for(lambda: (root / "settled").exists()),
                                "The first frame must commit its cache before the next resize.")
                (root / "gate").unlink()
                (root / "release").unlink()
                frames = output.count(b"prefix z zoom")
                process.send_signal(signal.SIGWINCH)
                self.assertTrue(wait_for(lambda: (root / "gate").exists()),
                                "A resize after drawing must start another frame.")
                process.send_signal(signal.SIGWINCH)
                (root / "release").touch()
                self.assertTrue(wait_for(lambda: output.count(b"prefix z zoom") >= frames + 2),
                                "A resize during drawing must trigger an additional complete frame.")
                self.assertIsNone(process.poll(), "The pane must remain alive after both resizes.")
            finally:
                os.killpg(process.pid, signal.SIGTERM)
                process.communicate(timeout=5)
                selector.close()


if __name__ == "__main__":
    unittest.main()
