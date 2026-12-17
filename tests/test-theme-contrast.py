#!/usr/bin/env python3
"""Check normal text contrast on each skin surface (WCAG relative luminance)."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def luminance(hex_color):
    rgb = [int(hex_color[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    linear = [v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4 for v in rgb]
    return sum(v * w for v, w in zip(linear, (.2126, .7152, .0722)))


def ratio(a, b):
    lo, hi = sorted((luminance(a), luminance(b)))
    return (hi + .05) / (lo + .05)


assert ratio('#FFFFFF', '#000000') == 21
assert ratio('#64748B', '#0B1220') < 4.5  # The previous subtle color must fail.
failures = []
print('skin | pair | ratio')
for path in sorted((ROOT / 'share/themes').glob('*.sh')):
    slots = dict(re.findall(r'(T_\w+)="(#[0-9A-Fa-f]{6}|)"', path.read_text()))
    slots['T_GROUND'] = slots['T_GROUND'] or '#000000'
    for slot in ('T_INK', 'T_INK2'):
        assert luminance(slots[slot]) <= .85, (path.stem, slot)
    for fg in ('T_INK', 'T_INK2', 'T_MUTED', 'T_HINT', 'T_ACC', 'T_RUN',
               'T_OK', 'T_ATT', 'T_BAD', 'T_CODEX', 'T_AGY', 'T_QWEN'):
        for bg in ('T_GROUND', 'T_BAR', 'T_SUNKEN'):
            value = ratio(slots[fg], slots[bg])
            print(f'{path.stem} | {fg}/{bg} | {value:.2f}:1')
            if value < 4.5:
                failures.append(f'{path.stem}: {fg}/{bg} = {value:.2f}')
assert not failures, '\n'.join(failures)
print('PASS: 144 text/background pairs meet 4.5:1')
