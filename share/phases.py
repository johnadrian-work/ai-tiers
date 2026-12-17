"""Observable helper phases. One ai-task observer writes each agent's timing ledger."""
import contextlib
import io
import json
import math
import os
import re
import signal
import shlex
import sys
import time
import tempfile
import unicodedata
from pathlib import Path

PHASES = ('queued', 'reading', 'searching', 'analyzing', 'editing', 'testing', 'answer', 'seen')


def clean(text):
    text = str(text)
    text = re.sub(r'\x1b\][^\x07\x1b]*(?:\x07|\x1b\\|$)|\x1b\[[0-?]*[ -/]*[@-~]|\x1b.', '', text)
    return ''.join(c for c in text if unicodedata.category(c) not in ('Cc', 'Cf'))


def clip_cells(text, width):
    text = clean(text)
    width = max(0, int(width))
    def cells(c):
        return 0 if unicodedata.category(c) in ('Mn', 'Me', 'Cf', 'Cc') else 2 if unicodedata.east_asian_width(c) in ('W', 'F') else 1
    if sum(map(cells, text)) <= width:
        return text
    out, used = '', 0
    for c in text:
        if used + cells(c) > width - 1: break
        out += c
        used += cells(c)
    return out + ('…' if width else '')


def plan_steps(text):
    text = '\n'.join(clean(line.replace('\t', ' ')) for line in text.splitlines())
    return re.findall(r'^[ \t]*(?:[-*]|[0-9]+\.)[ \t]+\[([ xX~])\][ \t]*(.*)$', text, re.M)


def plan_progress(run, now=None, steps=None):
    """Persist first observation of each active checklist line between redraws."""
    now = time.time() if now is None else now
    root = Path(run)
    if steps is None:
        try: text = (root / 'plan.md').read_text(errors='replace')
        except OSError: text = ''
        steps = plan_steps(text)
    state = root / '.plan-timing.json'
    try:
        previous = json.loads(state.read_text())
        if not isinstance(previous, dict): previous = {}
    except (OSError, ValueError): previous = {}
    active = {}
    for i, (mark, label) in enumerate(steps):
        if mark != '~': continue
        key = str(i) + ':' + label
        start = previous.get(key, now)
        if isinstance(start, bool) or not isinstance(start, (int, float)) or not math.isfinite(start): start = now
        active[key] = min(start, now)
    if active != previous:
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(dir=root, prefix='.plan-timing.', suffix='.tmp', mode='w', delete=False) as handle:
                temporary = handle.name
                json.dump(active, handle)
            os.replace(temporary, state)
        except OSError: pass
        finally:
            if temporary:
                try: os.unlink(temporary)
                except OSError: pass
    return (sum(mark.lower() == 'x' for mark, _ in steps), len(steps),
            sum(mark == ' ' for mark, _ in steps),
            int(max(0, now - next(iter(active.values())))) if active else None)


def plan_frame(run, width, rows, layout):
    width, rows = max(3, int(width)), max(1, int(rows))
    try: text = (Path(run) / 'plan.md').read_text(errors='replace')
    except OSError: text = ''
    steps = plan_steps(text)
    done, total, pending, elapsed = plan_progress(run, steps=steps)
    cur = next((i for i, (mark, _) in enumerate(steps) if mark == '~'),
               next((i for i, (mark, _) in enumerate(steps) if mark == ' '), -1))
    timer = '—' if elapsed is None else f'{elapsed//60}m{elapsed%60:02d}s'
    header = f'PLAN · {done}/{total}  current step {timer} · ~{total-done} left'
    output = []
    if not total:
        output = ['plan.md has no checklist lines' if text else 'no steps yet · claude writes the plan here']
    elif done == total:
        output = [f'All {total} ' + ('step' if total == 1 else 'steps') + ' done · last: ' + steps[-1][1]]
    else:
        # Show the current step alone when only one row is available.
        start = cur if rows == 1 else max(0, cur-1)
        stop = cur+1 if rows == 1 else min(total, cur+2)
        for i in range(start, stop):
            mark, label = steps[i]
            output.append('● ' + clip_cells(label, width-8) + ' ← now' if i == cur else ('✓ ' if mark.lower() == 'x' else '○ ') + label)
    print(header)
    if rows > len(output):
        filled = width * done // total if total else 0
        print('━' * filled + '─' * (width-filled))
    for row in output[:rows]: print(clip_cells(row, width))


def shorten_paths(text, project=None, home=None):
    text = str(text)
    project = str(project or os.environ.get('AI_PROJECT', os.getcwd())).rstrip('/')
    home = str(home or Path.home()).rstrip('/')
    replacements = {}
    for value, replacement in ((home, '~'), (project, '.')):
        if value:
            for form in (value, str(Path(value).resolve())):
                replacements[form] = replacement
    # Normalize repeated path slashes, including the path part of file URIs.
    text = re.sub(r'(file:)?/{2,}(?=(?:home|Users)/)', lambda m: 'file:///' if m[1] else '/', text)
    boundary = r'(?:(?<![\w.~-])|(?<=-[A-Za-z]))'
    for value in sorted(replacements, key=len, reverse=True):
        replacement = replacements[value]
        text = re.sub(boundary + re.escape(value) + r'(?=$|[/\s:,)\]=\"\';|<>&#{}])',
                      lambda m: replacement, text)
    text = re.sub(boundary + r'/(?:home|Users)/[^/\s:,)\]=\"\';|<>&#{}]+', '~', text)
    text = re.sub(r'(?<![\w.-])~[^/\s:,)\]=\"\';|<>&#{}]+(?=$|[/\s:,)\]=\"\';|<>&#{}])', '~', text)
    return re.sub(r'(?<![\w.])\./', '', text)


def strip_cd(text):
    """Remove a directory wrapper only when a following command exists."""
    return re.sub(
        r"^cd\s+(?:\"[^\"]*\"|'[^']*')(?=[^\s/;&|\"'])|"
        r"^cd\s+(?:\"[^\"]*\"|'[^']*'|[^\s;&|])+\s*(?:&&|;)\s*(?=\S)",
        '', text)


def readable_action(action, project=None, home=None):
    text = clean(action).strip()
    step = re.match(r'· step \d+ (\S+) \S+\s*(.*)', text)
    if step:
        tool, text = step.groups()
        if tool != 'run_command': text = tool + ' ' + text
    text = re.sub(r"^/bin/bash -lc ([\"'])(.*)\1 in /.*$", r"\2", text)
    text = shorten_paths(strip_cd(text), project, home)
    try: words = shlex.split(text)
    except ValueError: words = text.split()
    tool = words[0] if words else ''
    args = words[1:]
    if tool in ('cat', 'head', 'tail', 'sed', 'ls', 'read_file', 'view_file', 'list_dir'):
        verb = 'read'
        if tool == 'sed' and '-i' in args: verb = 'edit'
        if tool == 'sed' and '-n' in args:
            i = args.index('-n'); args = args[i+2:]
        args = [a for a in args if not a.startswith('-')]
    elif tool in ('rg', 'grep', 'find', 'glob', 'web', 'search_web', 'grep_search', 'find_by_name'):
        verb = 'search'
    elif tool in ('write_file', 'write_to_file'):
        verb = 'write'
    elif tool in ('apply_patch', 'edit_file', 'replace_file', 'notebook_edit'):
        verb = 'edit'
    elif tool in ('thinking', 'think', 'agent_response', 'codex'):
        verb = 'think'
    else:
        verb = 'run' if tool else 'think'
        if tool == 'run_command': pass
        else: args = words
    obj = ' '.join(args)
    if verb == 'search':
        values = [a for a in args if not a.startswith('-')]
        if values:
            obj = '"' + values[0] + '" in ' + (' '.join(values[1:]) or 'repo')
    return verb + '  ' + shorten_paths(obj, project, home)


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
    line = strip_cd(line)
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
    if state == 'idle':
        return '—'
    if state == 'queued':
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
    def duration(seconds):
        seconds = int(seconds)
        return f'{seconds}s' if seconds < 60 else f'{seconds//60}m{seconds%60:02d}s'

    chips = []
    for p in PHASES:
        if p == "editing" and not any(e.get("writable") for e in events): continue
        glyph = ('✗' if state == 'failed' else '●') if p == phase else '✓' if (p == 'queued' and phase != 'queued') or p in elapsed or (p == 'answer' and phase == 'seen') else '○'
        chips.append(f'{glyph} {p}' + (f' {duration(elapsed[p])}' if p in elapsed else ''))
    strip_rows = []
    if state == 'idle':
        strip_rows.append('—')
    elif int(height) < 10:
        glyph = '✗' if state == 'failed' else '●'
        strip_rows.append(f'{glyph} {phase}' + (f' {duration(elapsed[phase])}' if phase in elapsed else ''))
    # Wrap whole chips, never split words or terminal controls.
    row = ''
    for chip in ([] if strip_rows else chips):
        if row and len(row) + len(chip) + 3 > width:
            strip_rows.append(row); row = ''
        row += (' · ' if row else '') + chip
    if row: strip_rows.append(row)
    # Balance the last two rows so one pending chip is never stranded alone.
    if len(strip_rows) > 1 and ' · ' not in strip_rows[-1] and ' · ' in strip_rows[-2]:
        previous, last = strip_rows[-2].rsplit(' · ', 1)
        if len(last) + 3 + len(strip_rows[-1]) <= width:
            strip_rows[-2:] = [previous, last + ' · ' + strip_rows[-1]]
    for row in strip_rows: print(clip_cells(row, width))
    events = [e for e in events if e.get('action') != 'task started' and readable_action(e.get('action', '')).strip() != 'think']
    capacity = max(0, min(8, int(height) - (5 if int(height) >= 10 else 3) - len(strip_rows)))
    if not events and state not in ('queued', 'idle'):
        try:
            with open(Path(run) / (agent + '.log'), 'rb') as f:
                f.seek(int(offset))
                stamp = (Path(run) / (agent + '.log')).stat().st_mtime
                lines = f.read().decode(errors='replace').split('\n')
                events = [dict(time=stamp, action=a) for _, a in actions(lines)]
                if not events:
                    events = [dict(time=stamp, action='think ' + clean(line))
                              for line in [clean(line).strip() for line in lines if clean(line).strip()][-max(1, capacity):]]
        except (OSError, ValueError, OverflowError): pass
    events = [e for e in events if readable_action(e.get('action', '')).strip() != 'think']
    if events and capacity:
        print('NOW')
        unique = {}
        for i, event in enumerate(events):
            step = re.match(r'^· step (\d+)\b', clean(event.get('action', '')))
            key = ('step', step[1]) if step else ('event', i)
            unique.pop(key, None)
            unique[key] = event
        for event in list(unique.values())[-capacity:]:
            try: stamp = time.strftime('%H:%M:%S', time.localtime(event['time']))
            except (ValueError, OverflowError, OSError): stamp = '--:--:--'
            print(clip_cells(stamp + '  ' + readable_action(event.get('action', '')), width))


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
    if mode == 'plan-frame': plan_frame(*args)
    elif mode == 'prompt':
        print(shorten_paths(clean(Path(args[0]).read_text(errors='replace').replace('\n', ' '))))
    elif mode == 'plan':
        done, total, pending, elapsed = plan_progress(args[0])
        timer = '—' if elapsed is None else f'{elapsed//60}m{elapsed%60:02d}s'
        print(f'PLAN · {done}/{total}  current step {timer} · ~{total-done} left')
        width = max(1, int(args[1]))
        filled = width * done // total if total else 0
        print(filled)
    elif mode == 'classify': print(phase_of(' '.join(args)))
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
