#!/bin/bash
# Render a crash without closing live helpers. Exit 10 requests a fresh restart.
set -u
run=$1; rc=$2
here=$(dirname "$(readlink -f "$0")")
# shellcheck source=share/theme.sh
. "$here/theme.sh"
if [ -n "${NO_COLOR:-}" ]; then ansi() { :; }; fi
printf 'failed\n' > "$run/claude.status"
tmux set -p -t "$TMUX_PANE" @st failed
tmux set -p -t "$TMUX_PANE" @label "CLAUDE · orchestrator · exited rc=$rc"
if [ "$(tmux display -p -t "$TMUX_PANE" '#{window_zoomed_flag}:#{pane_active}')" = 1:1 ]; then
  tmux resize-pane -Z -t "$TMUX_PANE"
fi
tmux set -w -t "$TMUX_PANE" @team_layout_focus 0
error=$(cat "$run/claude.error" 2>/dev/null)
if [ -z "$error" ]; then error=$(tmux capture-pane -p -t "$TMUX_PANE" | sed '/^[[:space:]]*$/d' | tail -1); fi
error=$(printf '%s' "${error:-(no error output captured)}" | "$here/../bin/ai-pane" --clean)
width=$(tmux display -p -t "$TMUX_PANE" '#{pane_width}')
running=0
declare -A supervised
for job in "$run"/jobs/*; do
  [ -d "$job" ] && [ ! -f "$job/rc" ] || continue
  running=$((running+1))
  agent=${job##*/}; supervised[${agent%%.*}]=1
done
# Count foreground workers only when no live supervised job covers that agent.
for status in "$run"/*.status; do
  [ -f "$status" ] || continue
  [ "$status" != "$run/claude.status" ] || continue
  agent=${status##*/}; agent=${agent%.status}
  [ -z "${supervised[$agent]:-}" ] || continue
  case "$(cat "$status" 2>/dev/null)" in running|stalled) running=$((running+1));; esac
done
label=helpers; [ "$running" -ne 1 ] || label=helper
reset=''; clear=''
if [ -z "${NO_COLOR:-}" ]; then reset=$(printf '\033[0m'); clear=$(printf '\033[H\033[2J'); fi
saved_run=$run
case "$run" in "$HOME"/*) saved_run="~${run#"$HOME"}" ;; esac
case ",${AI_BELL:-waiting,permission,failed}," in *,failed,*) printf '\a';; esac
printf '%s%s✗ CLAUDE · orchestrator · exited rc=%s%s\n%s%s\nRun saved:\n%s\n%s %s still running\nEnter close session    r restart claude in this run\n' \
  "$clear" "$(ansi "$T_BAD")" "$rc" "$reset" "$(ansi "$T_INK")" "${error:0:${width:-80}}" "$saved_run" "$running" "$label"
printf '%s' "$reset"
while IFS= read -rsn1 key; do
  case "$key" in
    '') exit 0 ;;
    r|R)
      printf 'running\n' > "$run/claude.status"
      tmux set -p -t "$TMUX_PANE" @st running
      tmux set -p -t "$TMUX_PANE" @label 'CLAUDE · orchestrator'
      : > "$run/claude.error"
      restarts=$(cat "$run/claude.restarts" 2>/dev/null); restarts=${restarts:-0}
      printf '%s\n' "$((restarts+1))" > "$run/claude.restarts"
      printf '\n↻ restarting claude in %s…\n' "$run"
      exit 10 ;;
    $'\033') while IFS= read -rsn1 -t 0.05 key; do :; done ;;
  esac
done
