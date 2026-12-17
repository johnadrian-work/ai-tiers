# DETAIL rendering evidence for 0.47.0

The four `.ansi` files contain renderer output for `sample.md`, at 76 columns.
`preview.html` translates their ANSI foreground, background, and bold styles into HTML for visual inspection.
It is an evidence view, not a replacement for the terminal UI.

Reproduce the captures from the repository root:

```bash
for skin in emerald cobalt brass catppuccin; do
  AI_THEME=$skin source share/theme.sh
  env -u NO_COLOR python3 -I share/md-render.py 76 \
    "$T_INK" "$T_ACC" "$T_MUTED" "$T_HINT" "$T_GROUND" \
    < docs/media/render-0.47.0/sample.md \
    > "docs/media/render-0.47.0/$skin.ansi"
done
python3 -I tests/test-theme-contrast.py > docs/media/render-0.47.0/contrast.txt
python3 -I tests/test-md-render.py
```

Browser inspection showed accent headings without markers, muted inline code, visible URLs, and clean bullets in all four skins.
The browser reported no JavaScript errors. Its only console error was an unrelated missing favicon (HTTP 404).
This verifies the renderer captures, not live provider sessions.

`contrast.txt` reports 144 pairs: 12 text slots on three surfaces in each of four skins.
Every pair meets 4.5:1. Decorative border slots are excluded.
All body ink colors have relative luminance at most 0.85. Emerald inherits the terminal background; these captures and contrast checks assume black.
