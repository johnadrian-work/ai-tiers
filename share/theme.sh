# ai-team theme — the one place a colour of the team screen is loaded from (0.26.0; skins since 0.30.0).
# Sourced by bin/ai-team (tmux styles, as hex) and bin/ai-pane (panel text, as truecolor through `ansi`).
# Until 0.25.5 every hex was typed 2-6 times across the two scripts; a re-theme meant finding them all.
#
# A skin is one file in share/themes/<name>.sh that sets the same 17 variables. AI_THEME picks it
# (default: emerald). The name is letters, digits and `-` only — it becomes a path — and a name with no
# file falls back to emerald with one line on stderr, so a typo never leaves the screen without colours.
# ai-team resolves the name once and hands it to its panes; a run keeps the skin it started with.

_theme_dir="$(dirname "${BASH_SOURCE[0]}")/themes"
_theme="${AI_THEME:-emerald}"
case "$_theme" in poarta) _theme=emerald ;; vatra) _theme=cobalt ;; v7) _theme=brass ;; esac
if [[ ! "$_theme" =~ ^[a-z0-9-]+$ ]] || [ ! -f "$_theme_dir/$_theme.sh" ]; then
  # shellcheck disable=SC2012  # skin file names are [a-z0-9-] by the rule above
  echo "ai-tiers: unknown skin '$_theme' — using emerald (available: $(ls "$_theme_dir" | sed 's/\.sh$//' | tr '\n' ' ' | sed 's/ $//'))" >&2
  _theme=emerald
fi
AI_THEME="$_theme"
# shellcheck source=themes/emerald.sh
. "$_theme_dir/$_theme.sh"
unset _theme _theme_dir

# #RRGGBB → the truecolor foreground sequence
ansi() { local h=${1#\#}; printf '\033[38;2;%d;%d;%dm' "$((16#${h:0:2}))" "$((16#${h:2:2}))" "$((16#${h:4:2}))"; }
