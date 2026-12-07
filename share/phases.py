"""Observable helper phases. One ai-task observer writes each agent's timing ledger."""
import contextlib
import io
import json
import math
import os
import re
import signal
import sys
import time
import unicodedata
from pathlib import Path

PHASES = ('queued', 'reading', 'searching', 'analyzing', 'editing', 'testing', 'answer', 'seen')


def clean(text):
    text = str(text)
    text = re.sub(r'\x1b\][^\x07\x1b]*(?:\x07|\x1b\\|$)|\x1b\[[0-?]*[ -/]*[@-~]|\x1b.', '', text)
    return ''.join(c for c in text if unicodedata.category(c) not in ('Cc', 'Cf'))


def phase_of(line):
    line = clean(line).lower()
    step = re.match(r'· step \d+ (\S+) \S+\s*(.*)', line)
    if step:
        tool, line = step.groups()
        if tool in ('read_file', 'view_file', 'list_dir'): return 'reading'
        if tool in ('write_file', 'edit_file', 'replace_file', 'write_to_file'): return 'editing'
        if tool in ('web', 'search_web', 'grep_search', 'find_by_name'): return 'searching'
        if tool != 'run_command': return 'analyzing'
    line = re.sub(r"^/bin/bash -lc [\"']?", '', line)
    if re.match(r'(?:cat|sed|head|tail|ls|read_file|view_file|list_dir)\b', line): return 'reading'
    if re.search(r'(?:^|[;&|]\s*)(?:pytest\b|cargo test\b|npm (?:run )?test\b|(?:\./)?tests/[^\s]+\.(?:sh|py))', line): return 'testing'
    if re.match(r'(?:apply_patch|replace_file|write_to_file|write_file|edit_file|notebook_edit)\b', line): return 'editing'
    if re.match(r'(?:grep|rg|find|glob|web|search_web|grep_search|find_by_name)\b', line): return 'searching'
    return 'analyzing'


def actions(lines):
    command = False
    for line in lines:
        line = clean(line).strip()
        if line == 'exec':
            command = True
            continue
        if command:
            command = False
            command_text = re.sub(r"^/bin/bash -lc ([\"'])(.*)\1 in /.*$", r"\2", line)
            yield phase_of(line), command_text
        elif line.startswith('· step '):
            yield phase_of(line), line
        elif line in ('thinking', 'codex'):
            yield 'analyzing', line


def read_events(run, agent):
    events = []
    try:
        for line in (Path(run) / (agent + '.phases')).read_text(errors='replace').splitlines():
            try:
                d = json.loads(line)
                if d['phase'] in PHASES and not isinstance(d['time'], bool) and isinstance(d['time'], (int, float)) and math.isfinite(d['time']):
                    cur = (Path(run) / (agent + '.cur')).read_text(errors='replace').split()[0]
                    if str(d.get('task')) == cur:
                        events.append(d)
            except (OSError, ValueError, KeyError, TypeError, IndexError, OverflowError):
                pass
    except OSError:
        pass
    return events


def current(run, agent, state, offset=0, unseen='1'):
    if state in ('idle', 'queued'):
        return 'queued'
    if state == 'done':
        return 'answer' if unseen == '1' else 'seen'
    events = read_events(run, agent)
    if events:
        return events[-1]['phase']
    try:
        with open(Path(run) / (agent + '.log'), 'rb') as f:
            f.seek(int(offset))
            found = list(actions(f.read().decode(errors='replace').splitlines()))
        if found:
            return found[-1][0]
    except (OSError, ValueError, OverflowError):
        pass
    return 'analyzing'


def watch(run, agent, offset, parent, task, writable="0"):
    stopped = False
    def stop(*_):
        nonlocal stopped
        stopped = True
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    with open(Path(run) / (agent + '.log'), errors='replace') as source, open(Path(run) / (agent + '.phases'), 'w', buffering=1) as ledger:
        source.seek(int(offset))
        ledger.write(json.dumps(dict(task=task, writable=writable == "1", time=time.time(), phase='analyzing', action='task started')) + '\n')
        pending = ''
        while True:
            chunk = source.read()
            pending += chunk
            lines = pending.splitlines(keepends=True)
            pending = ''
            if lines and not lines[-1].endswith('\n'):
                pending = lines.pop()
            # Keep exec paired with its next line even when delivered in separate reads.
            if lines and lines[-1].strip() == 'exec':
                pending = lines.pop() + pending
            for phase, action in actions(lines):
                if phase == "editing" and writable != "1": phase = "analyzing"
                ledger.write(json.dumps(dict(task=task, writable=writable == "1", time=time.time(), phase=phase, action=action)) + '\n')
            if stopped or os.getppid() != int(parent):
                break
            time.sleep(.05)


def detail(run, agent, state, offset, unseen, width, height):
    width = max(3, int(width))
    phase = current(run, agent, state, offset, unseen)
    events = [] if state in ('queued', 'idle') else read_events(run, agent)
    elapsed = {}
    end = time.time()
    if state not in ('running', 'stalled'):
        try: end = (Path(run) / (agent + '.status')).stat().st_mtime
        except OSError: pass
    for i, event in enumerate(events):
        until = events[i+1]['time'] if i+1 < len(events) else end
        elapsed[event['phase']] = elapsed.get(event['phase'], 0) + max(0, until-event['time'])
    if phase in ('answer', 'seen'):
        seen_at = time.time()
        if phase == 'seen':
            try:
                task = (Path(run) / (agent + '.cur')).read_text(errors='replace').split()[0]
                seen_at = (Path(run) / f'{agent}.{task}.seen').stat().st_mtime
            except (OSError, IndexError): pass
        elapsed['answer'] = max(0, seen_at - end)
        if phase == 'seen': elapsed['seen'] = max(0, time.time() - seen_at)
    chips = []
    for p in PHASES:
        if p == "editing" and not any(e.get("writable") for e in events): continue
        glyph = '●' if p == phase else '✓' if (p == 'queued' and phase != 'queued') or p in elapsed or (p == 'answer' and phase == 'seen') else '○'
        chips.append(f'{glyph} {p}' + (f' {int(elapsed[p])}s' if p in elapsed else ''))
    if int(height) < 10:
        print(f'● {phase}' + (f' {int(elapsed[phase])}s' if phase in elapsed else ''))
        return
    # Wrap whole chips, never split words or terminal controls.
    row = ''
    for chip in chips:
        if row and len(row) + len(chip) + 3 > width:
            print(row); row = ''
        row += (' · ' if row else '') + chip
    if row: print(row)
    if not events and state not in ('queued', 'idle'):
        try:
            with open(Path(run) / (agent + '.log'), 'rb') as f:
                f.seek(int(offset))
                stamp = (Path(run) / (agent + '.log')).stat().st_mtime
                events = [dict(time=stamp, action=a) for _, a in actions(f.read().decode(errors='replace').splitlines())]
        except (OSError, ValueError, OverflowError): pass
    if events:
        print('NOW')
        unique = {}
        for i, event in enumerate(events):
            step = re.match(r'^· step (\d+)\b', clean(event.get('action', '')))
            key = ('step', step[1]) if step else ('event', i)
            unique.pop(key, None)
            unique[key] = event
        for event in list(unique.values())[-3:]:
            try: stamp = time.strftime('%H:%M:%S', time.localtime(event['time']))
            except (ValueError, OverflowError, OSError): stamp = '--:--:--'
            print((stamp + '  ' + clean(event.get('action', '')))[:width])
    if state in ('running', 'stalled', 'failed'): print('tail of ' + agent + '.log')


def stats(run, agent, offset):
    try:
        with open(Path(run) / (agent + '.log'), 'rb') as f:
            f.seek(int(offset))
            lines = f.read().decode(errors='replace').splitlines()
    except (OSError, ValueError, OverflowError):
        return
    steps = {}
    tools = sum(line == 'exec' for line in lines)
    for line in lines:
        match = re.match(r'· step (\d+) (\S+) ', line)
        if match: steps[int(match[1])] = match[2]
    if steps:
        internal = sum(v in ('agent_response', 'user_input') for v in steps.values())
        print(f'step {max(steps)} · {len(steps)-internal} tool · {internal} internal')
    elif tools:
        print(f'{tools} tool')


if __name__ == '__main__':
    mode, *args = sys.argv[1:]
    if mode == 'classify': print(phase_of(' '.join(args)))
    elif mode == 'watch': watch(*args)
    elif mode == 'current': print(current(*args))
    elif mode == 'batch':
        for line in sys.stdin:
            parts = line.rstrip('\n').split('\t')
            if len(parts) == 4:
                agent, state, offset, unseen = parts
                print(agent + '\t' + current(args[0], agent, state, offset, unseen))
    elif mode == 'frame':
        if args[2] not in ('idle', 'queued'):
            output = io.StringIO()
            with contextlib.redirect_stdout(output): stats(*args[:2], args[3])
            print(output.getvalue().strip())
        else: print()
        detail(*args)
    elif mode == 'detail': detail(*args)
    elif mode == 'stats': stats(*args)
