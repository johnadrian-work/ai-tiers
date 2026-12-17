#!/usr/bin/env python3
"""Session-local detach cursors and reattach summaries for tmux teams."""
import fcntl
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import termios
import time
import tty

sys.path.insert(0, str(Path(__file__).resolve().parent))
from phases import clean, plan_steps


def tmux(*args):
    return subprocess.run(['tmux', *args], capture_output=True, text=True).stdout.strip()


def read_optional(path):
    try:
        return path.read_text(errors='replace')
    except FileNotFoundError:
        return ''


def snapshot(run):
    steps = plan_steps(read_optional(run / 'plan.md'))
    return dict(detached_at=time.time(), plan=[sum(m.lower() == 'x' for m, _ in steps), len(steps)],
                plan_steps=[list(step) for step in steps],
                cursors={p.name: p.read_bytes().rfind(b'\n') + 1 for p in run.glob('*.tasks')})


def summary(run, before):
    after = snapshot(run)
    events = []
    for path in sorted(run.glob('*.tasks')):
        with path.open('rb') as handle:
            handle.seek(before['cursors'].get(path.name, 0))
            lines = handle.read().decode(errors='replace').splitlines()
        for line in lines:
            fields = line.split('\t')
            if len(fields) < 3 or fields[1] == 'start':
                continue
            task, outcome = fields[:2]
            reason = fields[3] if len(fields) > 3 else outcome
            label = 'answered' if outcome == 'done' else 'failed'
            if outcome != 'done' and reason != 'failed':
                label += f' ({clean(reason)})'
            glyph = '◆' if outcome == 'done' else '✗'
            events.append(f'{glyph} {clean(path.stem)} #{clean(task)} {label}')
    if after['plan_steps'] != before['plan_steps']:
        events.append(f"plan {before['plan'][0]} → {after['plan'][0]}/{after['plan'][1]}")
    if not events:
        return ''
    minutes = max(0, int((time.time() - before['detached_at']) / 60))
    elapsed = f'{minutes} min' if minutes else '< 1 min'
    state = clean(read_optional(run / 'claude.status')).strip()
    state = {'running': '● working', 'waiting': '? needs you', 'permission': '! approve',
             'failed': '✗ failed'}.get(state, state)
    return '\n'.join([f'CLAUDE · orchestrator · {state}', f'── while you were away · {elapsed} ──',
                      *events, 'u next unseen · any other key dismiss'])


def popup(run, window):
    message = (run / 'away-summary.txt').read_text()
    colors = []
    if not os.environ.get('NO_COLOR') and any(row.startswith(('◆ ', '✗ ')) for row in message.split('\n')):
        theme = Path(__file__).resolve().parent / 'theme.sh'
        try:
            colors = subprocess.check_output(
                ['bash', '-c', '. "$1"; ansi "$T_OK"; printf "\\n"; ansi "$T_BAD"',
                 'bash', str(theme)], text=True).splitlines()
        except (OSError, subprocess.CalledProcessError):
            colors = []  # A broken theme must not hide the summary; show it plain.
    if len(colors) == 2:
        message = '\n'.join(colors[0 if row.startswith('◆ ') else 1] + row + '\x1b[0m'
                            if row.startswith(('◆ ', '✗ ')) else row
                            for row in message.split('\n'))
    print(message.replace('\n', '\r\n'), flush=True)
    fd = sys.stdin.fileno()
    previous = termios.tcgetattr(fd)
    try:
        tty.setraw(fd)
        key = os.read(fd, 1)
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, previous)
    if key == b'u':
        subprocess.run([str(Path(__file__).resolve().parents[1] / 'bin/ai-pane'),
                        '--attention', str(run), window], check=False)


def event():
    # Switching sessions fires in the new session. Inspect all registered teams so
    # the previous session also records its last client's departure.
    sessions = [line.split('\t', 2) for line in
                tmux('list-sessions', '-F', '#{session_id}\t#{session_attached}\t#{@team_run}').splitlines()]
    for session, attached, directory in sorted((row for row in sessions if len(row) == 3), key=lambda row: int(row[1])):
        if not directory:
            continue
        run = Path(directory)
        try:
            with (run / 'detach.lock').open('w') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                path = run / 'detach.json'
                if int(attached) == 0:
                    if tmux('show', '-qv', '-t', session, '@team_watched') == '1' and not path.exists():
                        temporary = run / 'detach.tmp'
                        temporary.write_text(json.dumps(snapshot(run)))
                        temporary.replace(path)
                    continue
                tmux('set', '-t', session, '@team_watched', '1')
                if not path.exists():
                    continue
                try:
                    message = summary(run, json.loads(path.read_text()))
                    if message:
                        (run / 'away-popup').touch()
                finally:
                    path.unlink(missing_ok=True)
                if not message or read_optional(run / 'claude.status').strip() == 'failed':
                    (run / 'away-popup').unlink(missing_ok=True)
                    continue
                (run / 'away-summary.txt').write_text(message)
                client = tmux('list-clients', '-t', session, '-F', '#{client_name}').splitlines()[0]
                window = tmux('display', '-p', '-t', session, '#{window_id}')
                command = shlex.join(['python3', '-I', str(Path(__file__).resolve()), 'popup', str(run), window])
                width, height = map(int, tmux('display', '-p', '-t', session, '#{window_width} #{window_height}').split())
                if width < 40 or height < 10:
                    tmux('display-message', '-c', client, message.replace('\n', ' · '))
                    (run / 'away-popup').unlink(missing_ok=True)
                else:
                    fcntl.flock(lock, fcntl.LOCK_UN)
                    tmux('display-popup', '-c', client, '-t', session, '-E', '-y', '2',
                         '-w', '90%', '-h', str(min(height - 2, len(message.splitlines()) + 3)), command)
                    (run / 'away-popup').unlink(missing_ok=True)
        except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError):
            (run / 'detach.json').unlink(missing_ok=True)
            (run / 'away-popup').unlink(missing_ok=True)


if __name__ == '__main__':
    if sys.argv[1] == 'popup':
        popup(Path(sys.argv[2]), sys.argv[3])
    else:
        event()
