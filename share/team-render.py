"""One TEAM frame: parse verdict ledger once, clip by terminal cells, never wrap."""
import json
import sys
import unicodedata as u

run, cols, rows, now, focus, action, ct, *colors = sys.argv[1:]
def number(value, fallback=0):
    try: return int(value)
    except (ValueError, TypeError): return fallback

cols, rows, now, ct = (max(1, number(cols, 80)), max(1, number(rows, 10)), number(now), number(ct))
working, attention, ok, bad, hint, reset = colors
sys.stdin.reconfigure(encoding='utf-8', errors='replace')
def clean(text):
    import re
    text = re.sub(r'\x1b\][^\x07\x1b]*(?:\x07|\x1b\\|$)|\x1b\[[0-?]*[ -/]*[@-~]|\x1b.', '', text)
    return ''.join(c for c in text if u.category(c) != 'Cc')

action = clean(action)
agents = [list(map(clean, parts)) for line in sys.stdin
          if len(parts := line.rstrip('\n').split('\t')) == 10]
verdicts = {}
try:
    with open(run + '/verdicts.jsonl', 'rb') as stream:
        for line in stream:
            try:
                d = json.loads(line)
            except (ValueError, UnicodeError):
                continue
            if not isinstance(d, dict):
                continue
            task = d.get('task')
            if isinstance(task, bool) or not isinstance(task, (str, int)) or not str(task).isascii() or not str(task).isdigit():
                continue
            agent = d.get('agent')
            raw = d.get('verdict')
            if not isinstance(agent, str) or not isinstance(raw, str):
                continue
            verdict = {'confirmed': 'confirmed', 'partial': 'partial', 'rejected': 'rejected', 'confirmat': 'confirmed', 'respins': 'rejected'}.get(raw)
            if verdict:
                values = verdicts.setdefault((agent, (str(task).lstrip('0') or '0')), [])
                if verdict not in values:
                    values.append(verdict)
except OSError:
    pass


def width(s):
    return sum(0 if u.combining(c) or u.category(c) in ('Mn', 'Me', 'Cf', 'Cc') else 2 if u.east_asian_width(c) in ('W', 'F') else 1 for c in s)


def clip(s, n):
    if width(s) <= n:
        return s
    result = ''; used = 0
    for c in s:
        size = width(c)
        if used + size > max(0, n - 1):
            break
        result += c; used += size
    return result + ('…' if n else '')


def cell(s, n, right=False):
    s = clip(s, n)
    padding = ' ' * (n - width(s))
    return (padding + s if right else s + padding) + ' '


def duration(seconds):
    seconds = max(0, seconds)
    return f'{seconds}s' if seconds < 60 else f'{seconds//60}m{seconds%60:02d}s'


frame = []
if action:
    frame.extend([(f'ACT NOW · {action} · {duration(now-ct)}', attention), ('reply in the left pane', '')])
role = cols >= 66
model = cols >= 86
phase = cols >= 79  # PHASE drops before ROLE when the pane narrows
header = '    ' + cell('AGENT', 6) + cell('STATE', 17) + (cell('PHASE', 10) if phase else '') + cell('TASK', 5) + cell('TIME', 7, True)
if role: header += cell('ROLE', 12)
if model: header += cell('MODEL', 6)
compact = rows - len(frame) <= 1
if compact:
    parts = []
    for a, state, task, start, end, queue, specialty, model_name, unseen, phase_name in agents:
        symbol = {'running': '●', 'stalled': '!', 'queued': '…', 'done': '✓', 'failed': '✗'}.get(state, '○')
        label = phase_name if state in ('running', 'stalled') else 'new answer' if state == 'done' and unseen == '1' else 'answered' if state == 'done' else state
        parts.append(f"{'▸ ' if a == focus else ''}{symbol} {a} {label}")
    frame.append((' · '.join(parts), hint))
else:
    frame.append((header + 'VERDICT', ''))
capacity = max(0, rows - len(frame))
shown = [] if compact else agents; folded = []
if len(shown) > capacity:
    idle = [a for a in shown if a[1] == 'idle']
    shown = [a for a in shown if a[1] != 'idle']
    if len(shown) + bool(idle) <= capacity:
        if idle: folded = [(f'  ○ {len(idle)} idle · ' + ' '.join(a[0] for a in idle), hint)]
    else:
        ranks = {'failed': 0, 'stalled': 1, 'running': 2, 'queued': 3, 'done': 4}
        shown.sort(key=lambda a: ranks.get(a[1], 5))
        cap = max(0, capacity - 1)
        extra = shown[cap:] + idle; shown = shown[:cap]
        if capacity: folded = [(f'  +{len(extra)} · ' + ' '.join(a[0] for a in extra), hint)]
for a, state, task, start, end, queue, specialty, model_name, unseen, phase_name in shown:
    symbol, color = {'running': ('●', working), 'stalled': ('!', attention), 'done': ('✓', ok), 'failed': ('✗', bad), 'queued': ('…', hint)}.get(state, ('○', hint))
    label = {'running': 'working', 'done': 'new answer' if unseen == '1' else 'answered', 'failed': 'failed · not seen' if unseen == '1' else 'failed'}.get(state, state)
    if not phase and state in ('running', 'stalled'): label = phase_name
    task_label = '—'; verdict = '—'; elapsed = '—'
    if state == 'queued': task_label = '+' + queue
    elif state != 'idle' and task.isascii() and task.isdigit():
        task_label = '#' + task
        verdict = '/'.join(verdicts.get((a, (str(task).lstrip('0') or '0')), [])) or ('unchecked' if state == 'done' else '—')
    if state in ('running', 'stalled', 'done', 'failed'):
        elapsed = duration((now if state in ('running', 'stalled') else number(end)) - number(start))
    text = ('▸ ' if a == focus else '  ') + symbol + ' ' + cell(a, 6) + cell(label, 17) + (cell(phase_name, 10) if phase else '') + cell(task_label, 5) + cell(elapsed, 7, True)
    if role: text += cell(specialty, 12)
    if model: text += cell('—' if model_name == '-' else model_name, 6)
    frame.append((text + verdict, color))
frame.extend(folded)
sys.stdout.write('\x1b[H')
for i, (text, color) in enumerate(frame[:rows], 1):
    sys.stdout.write(f'\x1b[{i};1H{reset}{color}{clip(text, cols)}{reset}\x1b[K')
# Always emit erase-to-end, including an exactly full pane (no out-of-bounds cursor).
if len(frame) < rows:
    sys.stdout.write(f'\x1b[{len(frame)+1};1H\x1b[J')
else:
    sys.stdout.write('\x1b[J')
