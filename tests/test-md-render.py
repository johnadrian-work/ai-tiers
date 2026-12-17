#!/usr/bin/env python3
"""Exercise DETAIL formatting and its no-color path."""
import importlib.util
import os
from pathlib import Path
import re
import subprocess

spec = importlib.util.spec_from_file_location('md_render', Path(__file__).resolve().parents[1] / 'share/md-render.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
args = (72, '#E5E7EB', '#10B981', '#9CA3AF', '#858D9A', '#0A0A0A')
sample = '## Heading\nUse `code` and **bold**.\n- [Guide](https://example.com)\n```python\n# literal\n```'
os.environ.pop('NO_COLOR', None)
colored = '\n'.join(module.render(sample, *args))
plain = re.sub(r'\x1b\[[0-9;]*m', '', colored)
assert plain == 'Heading\nUse code and bold.\n• Guide (https://example.com)\n# literal'
assert '\033[38;2;156;163;175mcode' in colored
assert '\033[1mHeading' in colored
os.environ['NO_COLOR'] = '1'
assert '\n'.join(module.render(sample, *args)) == plain
assert all(len(line) <= 8 for line in module.render(sample, 8, *args[1:]))
# A failed Python invocation must preserve the original content and URL.
pane = (Path(__file__).resolve().parents[1] / 'bin/ai-pane').read_text()
function = pane[pane.index('render_md() {'):pane.index('# codex logs')]
fallback = subprocess.run(
    ['bash', '-c', 'clean() { cat; }; BIN=/nonexistent; '
     'T_INK=; T_ACC=; T_MUTED=; T_HINT=; T_GROUND=; ' + function +
     '\nrender_md "$1" 72', '_',
     str(Path(__file__).resolve().parents[1] / 'docs/media/render-0.47.0/sample.md')],
    text=True, capture_output=True, check=True)
assert '## Implementation result' in fallback.stdout
assert '[guide](https://example.com/guide)' in fallback.stdout
print('PASS: headings, code, emphasis, links, lists, fences, wrapping, NO_COLOR, Python failure fallback')

# Tabs must not change span offsets or truncate later text.
assert ''.join(module.render('a\tb trailing', 4, *args[1:])) == 'a\tb trailing'
assert '\n'.join(module.render('```foo```\n**after**', *args)) == 'foo\nafter'
assert '\n'.join(module.render('**`path`** and [`file`](url)', *args)) == 'path and file (url)'
os.environ.pop('NO_COLOR', None)
nested = '\n'.join(module.render('**`path`** and [`file`](url)', *args))
assert '\033[38;2;156;163;175m\033[1mpath' in nested
assert '\033[38;2;156;163;175mfile' in nested
assert next(module.render('body', *args)).startswith('\033[0m\033[38;2;229;231;235m')
assert '\033[48;' in next(module.render('body', *args))
assert '\033[48;' not in next(module.render('body', *args[:-1], ''))
missing = subprocess.run(['bash', '-c', function + '\nrender_md /nonexistent/absent.last.md 72'],
                         text=True, capture_output=True, check=True)
assert missing.stdout == missing.stderr == ''
print('PASS: tabs, single-line fences, nested code, line prefixes, missing Markdown')

# Shorter fences and other fence characters remain literal code.
for fence in ('````', '~~~~'):
    block = f'{fence}\n```\n~~~\n# literal\n{fence}\n## Heading'
    rendered = '\n'.join(module.render(block, *args))
    assert re.sub(r'\x1b\[[0-9;]*m', '', rendered) == '```\n~~~\n# literal\nHeading'
    assert '\033[38;2;156;163;175m# literal' in rendered
assert re.sub(r'\x1b\[[0-9;]*m', '', '\n'.join(
    module.render('```\ncode\n````` \t\n## Heading', *args))) == 'code\nHeading'
print('PASS: fence character, minimum closing length, longer closing fence')
