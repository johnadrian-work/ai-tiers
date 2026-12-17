#!/usr/bin/env python3
"""Render the small Markdown subset used by DETAIL with theme-supplied colors."""
import argparse
import os
import re
import sys
import textwrap


def render(text, width, ink, accent, muted, hint, ground):
    color = not os.environ.get('NO_COLOR')

    def fg(value):
        return '\033[38;2;%d;%d;%dm' % tuple(bytes.fromhex(value.lstrip('#'))) if color else ''

    base = fg(ink)
    if color and ground:
        base += '\033[48;2;%d;%d;%dm' % tuple(bytes.fromhex(ground.lstrip('#')))
    reset = '\033[0m' + base if color else ''
    def inline(line, style, bold=False):
        token = r'(`+)(.+?)\1|\[([^]]+)\]\(([^)]+)\)|\*\*(.+?)\*\*'
        pos = 0
        for match in re.finditer(token, line):
            yield from ((ch, style, bold) for ch in line[pos:match.start()])
            if match[2] is not None:
                yield from ((ch, muted, bold) for ch in match[2])
            elif match[3] is not None:
                yield from inline(match[3], style, bold)
                yield from ((ch, hint, False) for ch in ' (' + match[4] + ')')
            else:
                yield from inline(match[5], style, True)
            pos = match.end()
        yield from ((ch, style, bold) for ch in line[pos:])

    fence_char = None
    fence_length = 0
    for line in text.splitlines():
        if fence_char:
            if re.fullmatch(r' {0,3}' + re.escape(fence_char) +
                            r'{' + str(fence_length) + r',}[ \t]*', line):
                fence_char = None
                continue
        else:
            opening = re.match(r'^ {0,3}(`{3,})([^`]*$)|^ {0,3}(~{3,})(.*$)', line)
            if opening:
                fence = opening[1] or opening[3]
                fence_char, fence_length = fence[0], len(fence)
                continue
        fenced = fence_char is not None
        heading = not fenced and re.match(r'^ {0,3}#{1,6}\s+(.+?)(?:\s+#+)?$', line)
        if heading:
            line = heading[1]
        if not fenced:
            line = re.sub(r'^(\s*)[-+*]\s+', r'\1• ', line)
        # Wrap visible text before inserting ANSI sequences. Preserve inline styles across wraps.
        style = muted if fenced else accent if heading else ink
        spans = ([(ch, style, False) for ch in line] if fenced
                 else list(inline(line, style, bool(heading))))
        visible = ''.join(ch for ch, _, _ in spans)
        offset = 0
        for part in textwrap.wrap(visible, width=max(1, width), replace_whitespace=False,
                                  drop_whitespace=False, expand_tabs=False) or ['']:
            out = ''
            previous = None
            for ch, slot, bold in spans[offset:offset + len(part)]:
                if (slot, bold) != previous:
                    out += reset + fg(slot) + ('\033[1m' if color and bold else '')
                    previous = slot, bold
                out += ch
            offset += len(part)
            yield out + reset


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('width', type=int)
    for slot in ('ink', 'accent', 'muted', 'hint', 'ground'):
        parser.add_argument(slot)
    args = parser.parse_args()
    print('\n'.join(render(sys.stdin.read(), args.width, args.ink, args.accent,
                           args.muted, args.hint, args.ground)))
