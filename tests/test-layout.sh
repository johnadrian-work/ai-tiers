#!/bin/bash
# Layout test for ai-team: drives the real script in a private tmux server with a
# stub claude + stub agy, then reads the panes back. No network, no cost.
# Checks what the user sees: a single truncated brief line (also after a resize)
# and the thinnest border tmux has. Run: tests/test-layout.sh

# Assertions passed to eventually are evaluated at runtime.
# shellcheck disable=SC2034
set -uo pipefail
export AI_LAYOUT=classic
unset AI_THEME   # the suite checks the default skin; a skin exported in the user's shell must not leak in
export AI_CLAUDE_WORKERS=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)" && [ -d "$T" ] || { echo "mktemp failed" >&2; exit 1; }
SOCK="ai-layout-$$"
# Literal cmdline matching; never interpret temporary paths as regular expressions.
owned_pids() {
  python3 - "$1" <<'PYPROC'
import os
from pathlib import Path
import sys
needle = sys.argv[1].encode()
excluded = set()
pid = os.getpid()
while pid > 0:
    excluded.add(pid)
    try:
        pid = int(Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[1])
    except (OSError, ValueError, IndexError):
        break
for entry in Path("/proc").iterdir():
    if not entry.name.isdigit() or int(entry.name) in excluded:
        continue
    try:
        command = (entry / "cmdline").read_bytes().replace(b"\0", b" ")
        if needle in command:
            print(entry.name)
    except OSError:
        pass
PYPROC
}
cleanup() {
  [ -z "${KEEP:-}" ] || return 0
  touch "$T/claude.quit"
  tmux -L "$SOCK" kill-server 2>/dev/null || :
  local pid
  while read -r pid; do
    [ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null || :
  done < <(owned_pids "$T/")
  rm -rf "$T"
}
trap cleanup EXIT
# project name with $(...): must stay a name in the generated orchestrator.sh, never run
P="$T/pr\$(touch PWNED)oj"
mkdir -p "$T/sleep-bin" "$T/bin" "$T/home/.gemini/antigravity-cli" "$P"
ln -s "$(command -v sleep)" "$T/sleep-bin/sleep"
echo '{}' > "$T/home/.gemini/antigravity-cli/oauth_creds.json"
# claude stub: runs until the test says quit, then exits 3 (a crash must not take the panes down)
printf '#!/bin/bash\nprintf "%%s\\n" "$AI_RUN" >> "$AI_RUN/claude.invocations"\nprintf "%%s\\0" "$@" > "$AI_RUN/claude.argv.$(wc -l < "$AI_RUN/claude.invocations")"\nwhile [ ! -e %q ]; do sleep 0.2; done\nexit 3\n' "$T/claude.quit" > "$T/bin/claude"
# agy answers in stream-json (what ai-task asks for since 0.23.0): init + result
printf '#!/bin/bash\nprintf '"'"'%%s\\n'"'"' '"'"'{"event":"init","conversation_id":"570b24ea-f749-4425-95dd-324af9a6ca7f","init":{}}'"'"' '"'"'{"event":"result","result":{"status":"SUCCESS","response":"ok\\n"}}'"'"'\n' > "$T/bin/agy"
# aix stub: records its arguments (the conclusion must reach memory through `aix remember`)
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > %q\n' "$T/aix.args" > "$T/bin/aix"
chmod +x "$T/bin/claude" "$T/bin/agy" "$T/bin/aix"

pass=0; fail=0
tm() { tmux -L "$SOCK" "$@"; }
# shellcheck source=tests/lib/tmux-poll.sh
. "$REPO/tests/lib/tmux-poll.sh"
# Exercise the wait itself: immediate success, a partial frame, and a permanent failure.
check "Polling accepts an already complete frame" "$(
  eventually <<'CHECK' >/dev/null
check ready 7 7
CHECK
  printf '%s:%s' "$pass" "$fail"
)" "1:0"
check "Polling retries a partial seven-agent frame" "$(
  pass=0; fail=0; frame=1
  eventually <<'CHECK' >/dev/null
check delayed "$frame" 7
frame=7
[ "$check_actual" = "$check_expected" ]
CHECK
  printf '%s:%s:%s' "$pass" "$fail" "$frame"
)" "1:0:7"
# Absence alone must not accept a stale frame before the fixture appears.
check "Negative polling waits for the fixture and rejects its bad frame" "$(
  pass=0; fail=0; frame=0
  eventually <<'CHECK' >/dev/null
case "$frame" in
  0) rendered='○ agy idle' ;;
  1) rendered='● codex working #5 9999m' ;;
  *) rendered='● codex working #5 0s' ;;
esac
frame=$((frame+1))
check "partial fixture is rendered" "$(grep -c 'codex .*#5' <<<"$rendered")" 1 &&
check "no huge elapsed time" "$(grep -cE '[0-9]{4,}m' <<<"$rendered")" 0
CHECK
  printf '%s:%s:%s' "$pass" "$fail" "$frame"
)" "1:0:3"
# A missing state must fail, and its diagnostic must include the last captured pane.
(
  tm() { if [ "$1" = list-panes ]; then echo '%stub'; else echo 'partial roster: 1 idle'; fi; }
  eventually 0 <<'CHECK'
check "missing seven-agent frame" 1 7
CHECK
) > "$T/poll-timeout.log" 2>&1
poll_rc=$?
check "Polling timeout fails with expected/actual and captured pane" "$poll_rc:$(grep -c 'expected 7, got 1' "$T/poll-timeout.log"):$(grep -c 'partial roster: 1 idle' "$T/poll-timeout.log")" "1:1:1"

# Run the real DETAIL process with a resize held inside an in-flight frame.
python3 -I "$REPO/tests/test-pane-redraw.py" > "$T/redraw.log" 2>&1
redraw_rc=$?
check "DETAIL retains resize invalidation during drawing" "$redraw_rc" 0
[ "$redraw_rc" = 0 ] || cat "$T/redraw.log"

# Poll the rendered pane, allowing slow redraws under concurrent suite load.
wait_pane() {
  local target=$1 pattern=$2 forbidden=${3:-} attempt rendered
  for (( attempt=0; attempt<100; attempt++ )); do
    rendered=$(tm capture-pane -p -t "$target")
    if grep -qE "$pattern" <<< "$rendered"; then
      if [ -z "$forbidden" ] || ! grep -qE "$forbidden" <<< "$rendered"; then return 0; fi
    fi
    sleep 0.1
  done
  printf "Timed out waiting for %s in pane %s; captured pane:\n%s\n" "$pattern" "$target" "$rendered" >&2
  exit 1
}
# the bar as plain text: ai-pane --bar writes tmux styles (#[fg=…]) for the status line
barp() { "$REPO/bin/ai-pane" --bar "$@" | sed 's/#\[[^]]*\]//g'; }
chars() { printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | wc -c; }

# ~330 chars: 4+ rows in the right column — 0.20.0 sized it to 4 and the trailing newline
# scrolled the first row out (the user saw only a fragment of the brief)
brief="FIRST is the harness working correctly? What do the project notes say about the harness and hooks? How do we verify the right panels without losing brief lines? Show the changed files, version, tests and who reported each finding in the conclusion. LAST"
tm new-session -d -s launch -x 200 -y 50 -c "$T" \
  "env -i AI_LAYOUT=classic AI_CLAUDE_WORKERS=0 AI_SELF_IMPROVE='/test/legacy adapter.py' AI_SELF_IMPROVE_TIMEOUT=7 AI_MEMORY_ENABLED=1 AI_MEMORY_COMMAND='aix remember' HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" ai-team $(printf %q "$P"); $T/sleep-bin/sleep 30"
tm set-hook -g 'client-session-changed[0]' 'display-message preserved-hook'
wait_pane launch "number = toggle"
tm send-keys -t launch S-F5; tm send-keys -t launch Delete; sleep 0.2   # ESC[15;2~ / ESC[3~: digits inside must not toggle
tm send-keys -t launch Enter; wait_pane launch "roles:"          # workers: agy pre-checked
tm send-keys -t launch Enter; wait_pane launch "Worker mode:"          # roles: auto
tm send-keys -t launch Enter; wait_pane launch "^   >"          # helpers: free mode by default
tm send-keys -t launch -l "$brief"
# 0.25.0: the prompt goes through readline (-p). Printed with printf, an edit on the wrapped line
# (Home, type, End) redrew it from column 0: the prompt vanished and the rows overlapped.
tm send-keys -t launch C-a; tm send-keys -t launch -l "ZZ"; tm send-keys -t launch C-e
eventually <<'CHECK'
check "Brief editing preserves the prompt on wrapped lines" "$(tm capture-pane -p -t launch | grep -c '^   > ZZFIRST')" 1
CHECK
eventually <<'CHECK'
check "Brief editing preserves the ending" "$(tm capture-pane -p -t launch | grep -c 'conclusion\. LAST$')" 1
CHECK
tm send-keys -t launch Enter

sess=""
eventually 6 <<'CHECK'
sess=$(tm list-sessions -F '#{session_name}' 2>/dev/null | grep '^ai-pr-' | head -1)
check "Team session starts" "$([ -n "$sess" ] && echo yes || echo no)" yes
CHECK
eventually <<'CHECK'
check "sess setup labels PLAN" "$(tm list-panes -t "$sess" -F '#{@label}' | grep -c '^PLAN')" 1
CHECK
bp=$(tm list-panes -t "$sess" -F '#{pane_id} #{@label}' | awk '$2=="BRIEF"{print $1}')
brief_text() { tm capture-pane -p -t "$bp" | tr '\n' ' ' | tr -s ' '; }

eventually <<'CHECK'
check "BRIEF displays the first word" "$(brief_text | grep -c FIRST)" 1
CHECK
eventually <<'CHECK'
check "BRIEF has a fixed height" "$(tm display -p -t "$bp" '#{pane_height}')" 1
CHECK
eventually <<'CHECK'
w=$(tm display -p -t "$bp" '#{pane_width}')
# Count UTF-8 characters, including ▎ and …, even when awk is byte-oriented (mawk).
maxlen=$(tm capture-pane -p -t "$bp" | {
  m=0
  while IFS= read -r row; do
    n=$(chars "$row")
    (( n <= m )) || m=$n
  done
  printf '%s\n' "$m"
})
check "BRIEF reserves two columns on the right" "$(( maxlen <= w - 2 ))" 1
CHECK
eventually <<'CHECK'
check "BRIEF has a rule and left padding" "$(tm capture-pane -p -t "$bp" | sed '/^$/d' | grep -vc '^  ▎ [^ ]')" 0
CHECK
eventually <<'CHECK'
check "border thin (single)" "$(tm show -v -t "$sess" pane-border-lines)" single
CHECK
# quiet theme (0.21.4): the accent only on the active border + wordmark; no bold labels, no filled status block.
# Expected values come from share/theme.sh (0.26.0): the test follows the theme instead of one fixed orange —
# with a literal `bg=#F97316` the "no block" check passed for a block in any other colour.
# shellcheck source=../share/theme.sh
. "$REPO/share/theme.sh"
eventually <<'CHECK'
check "Popup uses the theme accent" "$(tm show -v -t "$sess" popup-border-style)" "fg=$T_ACC"
CHECK
eventually <<'CHECK'
check "Global session hook preserves existing index" "$(tm show-hooks -g | grep -c 'client-session-changed\[0\].*preserved-hook')" 1
CHECK
eventually <<'CHECK'
check "Global fallback uses its own index" "$(tm show-hooks -g | grep -c 'client-session-changed\[7949\].*session-state')" 1
CHECK
eventually <<'CHECK'
check "Theme uses an accent line for the active border" "$(tm show -v -t "$sess" pane-active-border-style)" "fg=$T_ACC"
CHECK
eventually <<'CHECK'
check "theme: labels without bold" "$(tm show -v -t "$sess" pane-border-format | grep -c 'bold')" 0
CHECK
eventually <<'CHECK'
check "Theme status bar has no filled block" "$(tm show -v -t "$sess" status-left | grep -c 'bg=')" 0
CHECK
check "Emerald theme uses an emerald accent" "$T_ACC" "#10B981"
fmt="$(tm show -v -t "$sess" pane-border-format)"
check "Attention labels use the attention color" "$(grep -o "fg=$T_ATT\\]? needs you\|fg=$T_ATT\\]! approve" <<<"$fmt" | wc -l)" 2
check "Working and attention labels use different colors" "$([ "$T_RUN" != "$T_ATT" ] && grep -c "fg=$T_RUN\\]● working" <<<"$fmt")" 1
# skins (0.30.0): AI_THEME picks share/themes/<name>.sh; every skin sets the same variables
skin() { ( export AI_THEME="$1"; . "$REPO/share/theme.sh"; eval "$2" ); }
vars="T_BAR T_SUNKEN T_INK T_INK2 T_MUTED T_HINT T_RULE T_RULE2 T_ACC T_RUN T_OK T_ATT T_BAD T_CODEX T_AGY T_QWEN"
for f in "$REPO"/share/themes/*.sh; do k=$(basename "$f" .sh)
  check "Skin $k defines 16 hex colors and an optional hex background" "$(skin "$k" 'n=0; for v in '"$vars"'; do [[ "${!v:-}" =~ ^#[0-9A-F]{6}$ ]] && n=$((n+1)); done; [[ "${T_GROUND-x}" =~ ^(#[0-9A-F]{6})?$ ]] && n=$((n+1)); echo $n' 2>&1)" 17
  check "Skin $k distinguishes working, waiting and failed colors" "$(skin "$k" '[ "$T_RUN" != "$T_ATT" ] && [ "$T_ATT" != "$T_BAD" ] && [ "$T_RUN" != "$T_BAD" ] && echo yes')" yes
done
check "All four neutral skins exist" "$(ls "$REPO/share/themes" | tr '\n' ' ')" "brass.sh catppuccin.sh cobalt.sh emerald.sh "
check "AI_THEME selects the palette" "$(skin catppuccin 'echo $T_ACC $T_GROUND')" "#89DCEB #1E1E2E"
check "Legacy poarta alias preserves the terminal background" "$(skin poarta 'echo "[$T_GROUND]"')" "[]"
check "Unknown skins fall back to emerald with one stderr line" "$(skin does-not-exist 'echo $AI_THEME $T_ACC' 2>"$T/skin.err"; grep -c "unknown skin 'does-not-exist'" "$T/skin.err")" "emerald #10B981
1"
touch "$T/evil.sh"
check "Skin names cannot traverse directories" "$(skin "../../../../$T/evil" 'echo $AI_THEME' 2>/dev/null)" emerald
eventually <<'CHECK'
check "Sessions retain their startup skin" "$(tm show-environment -t "$sess" AI_THEME)" "AI_THEME=emerald"
CHECK
eventually <<'CHECK'
check "Status bars receive the session skin in the tmux server environment" "$(grep -c '^AI_THEME=emerald exec ' "$(dirname "$(tm show -v -t "$sess" @team_bar | tr -d "'\\")")/bar.sh" 2>/dev/null)" 1
CHECK
eventually <<'CHECK'
check "Emerald leaves pane backgrounds unchanged" "$(tm show -wv -t "$sess" window-style)" ""
CHECK
check "All palette colors live in share/theme.sh" "$(grep -v '^[[:space:]]*#' "$REPO/bin/ai-team" "$REPO/bin/ai-pane" "$REPO/share/team-render.py" | grep -cE '#[0-9A-Fa-f]{6}|38;2;')" 0

h=$(tm display -p -t "$bp" '#{pane_height}')
tm resize-window -t "$sess" -y 51; tm resize-window -t "$sess" -y 49
eventually <<'CHECK'
check "BRIEF: height remains after resize" "$(tm display -p -t "$bp" '#{pane_height}')" "$h"
CHECK
eventually <<'CHECK'
check "BRIEF preserves the first word after resize" "$(brief_text | grep -c FIRST)" 1
CHECK
tm resize-window -t "$sess" -x 100
eventually <<'CHECK'
check "Narrow BRIEF occupies one line" "$(tm display -p -t "$bp" '#{pane_height}')" 1
CHECK
tm resize-window -t "$sess" -x 200

# agent pane (ai-pane): idle → answer, and the status bar reads the same files
ap=$(tm list-panes -t "$sess" -F '#{pane_id} #{@label}' | awk '$2=="DETAIL" {print $1}')
check "S-F5 and Delete do not deselect agy in the menu" "$([ -n "$ap" ] && echo yes || echo no)" yes
lp=$(tm list-panes -t "$sess" -F '#{pane_id} #{@label}' | awk '$2=="TEAM"{print $1}')
eventually <<'CHECK'
check "Idle agents appear idle in the roster and border" "$(tm capture-pane -p -t "$lp" | grep -c '[○▸] agy .*idle')/$(tm display -p -t "$ap" '#{@label}' | grep -c '· idle ·')" 1/1
CHECK
run=$(find "$T/home/.ai-runs" -mindepth 2 -maxdepth 2 -type d | head -1)
check "wizard Enter persists sandbox mode" "$(head -1 "$run/team.env")" AI_SANDBOX=1
check "wizard mode reaches orchestrator" "$(grep -c '^Workers run: sandboxed: no MCP, browser, network$' "$run/orchestrator.md")" 1
AI_RUN="$run" AI_PROJECT="$T" PATH="$T/bin:$REPO/bin:$PATH" ai-task agy "TEST task" >/dev/null
eventually <<'CHECK'
check "Agent pane shows the response after ai-task" "$(tm display -p -t "$ap" '#{@label}' | grep -cE '· (new answer|answered) ·')" 1
CHECK
eventually <<'CHECK'
check "Agent pane displays response text" "$(tm capture-pane -p -t "$ap" | grep -c '^  ok$')" 1
CHECK
eventually <<'CHECK'
check "Agent pane hides the raw log" "$(tm capture-pane -p -t "$ap" | grep -c 'AWAITING TASKS')" 0
CHECK
eventually <<'CHECK'
check "Status bar calls ai-pane --bar through the run bar.sh" "$(tm show -v -t "$sess" status-right | grep -c '#(#{@team_bar} #{window_width} ')/$(grep -c 'ai-pane --bar' "$run/bar.sh")" 1/1
CHECK
check "Status bar lists claude first and uses singular task labels" "$(barp "$run" | grep -c '^claude ● · 1 unseen · 0 working · 1 task · ')" 1
eventually <<'CHECK'
check "Status bar leaves status-format unchanged" "$(tm show -v -t "$sess" 'status-format[0]' | grep -c 'ai-pane')" 0
CHECK

# plan pane (0.25.0): claude's plan.md as a checklist, progress on the border and in the bar
pp=$(tm list-panes -t "$sess" -F '#{pane_id} #{@label}' | awk '$2=="PLAN"{print $1}')
eventually <<'CHECK'
check "PLAN: under DETAIL, above BRIEF" "$(tm list-panes -t "$sess" -F '#{@label}' | head -4 | awk '{print $1}' | tr '\n' ' ')" "CLAUDE TEAM DETAIL PLAN "
CHECK
eventually <<'CHECK'
check "PLAN: empty at startup" "$(tm capture-pane -p -t "$pp" | grep -c 'no steps yet')" 1
CHECK
ph=$(tm display -p -t "$pp" '#{pane_height}')
check "PLAN uses four compact rows in tall windows" "$ph" 4
printf -- '- [x] read the code\n- [~] delegate review to codex\n- [ ] write the conclusion\na line that is not a step\n' > "$run/plan.md"
eventually <<'CHECK'
check "PLAN displays completed, current and pending steps" "$(tm capture-pane -p -t "$pp" | grep -c -e '^  ✓ read the code$' -e '^  ● delegate review to codex ← now$' -e '^  ○ write the conclusion$')" 3
CHECK
eventually <<'CHECK'
check "PLAN hides lines that are not steps" "$(tm capture-pane -p -t "$pp" | grep -c 'not a step')" 0
CHECK
eventually <<'CHECK'
check "PLAN: progress on border" "$(tm display -p -t "$pp" '#{@label}' | cut -d' ' -f1-3)" "PLAN · 1/3"
CHECK
# 0.26.0: `ai-pane --plan` started from ANOTHER pane with its output captured must not rename that pane
TMUX="$(tm display -p '#{socket_path}'),0,0" TMUX_PANE="$bp" timeout 1 "$REPO/bin/ai-pane" --plan "$run" >/dev/null 2>&1
eventually <<'CHECK'
check "Running PLAN elsewhere preserves that pane label" "$(tm display -p -t "$bp" '#{@label}')" "BRIEF"
CHECK
check "bar: plan 1/3" "$(barp "$run" | grep -c 'plan 1/3')" 1
seq -f '- [x] step %g' 1 9 > "$run/plan.md"; printf -- '- [~] CURRENT step\n- [ ] step 11\n- [ ] step 12\n' >> "$run/plan.md"
eventually <<'CHECK'
check "Long PLAN keeps the current step visible" "$(tm capture-pane -p -t "$pp" | grep -c '● CURRENT step')/$(tm display -p -t "$pp" '#{@label}' | cut -d' ' -f1-3)" "1/PLAN · 9/12"
CHECK
# 0.25.2: a todo step above the finished ones must not hide the step in progress
{ printf -- '- [ ] deferred\n'; seq -f '- [x] step %g' 2 10; printf -- '- [~] ACTIVE step\n'; } > "$run/plan.md"
eventually <<'CHECK'
check "Current PLAN step takes priority over earlier pending steps" "$(tm capture-pane -p -t "$pp" | grep -c '● ACTIVE step')" 1
CHECK
# 0.25.2: escape sequences / CR in a step never reach the terminal (ESC[2J wiped the pane, CRLF erased the text)
printf -- '- [x] FIRST\r\n- [~] BEFORE\033[2J\033[HAFTER\r\n' > "$run/plan.md"
eventually <<'CHECK'
check "PLAN removes control sequences" "$(tm capture-pane -p -t "$pp" | grep -c -e '^  ✓ FIRST$' -e '^  ● BEFOREAFTER ← now$')" 2
CHECK
# 0.25.2: same size, same second (`[ ]` → `[x]`): the signature was size + whole seconds, so it was never redrawn
printf -- '- [ ] OLD1\n' > "$run/plan.md"; touch -d '@1700000000.1' "$run/plan.md"
wait_pane "$pp" OLD1
printf -- '- [x] NEW1\n' > "$run/plan.md"; touch -d '@1700000000.9' "$run/plan.md"
eventually <<'CHECK'
check "PLAN redraws same-size rewrites within the same second" "$(tm capture-pane -p -t "$pp" | grep -c 'All 1 step done · last: NEW1')" 1
CHECK
tm resize-window -t "$sess" -y 51; tm resize-window -t "$sess" -y 49
eventually <<'CHECK'
check "PLAN + BRIEF: heights remain after resize" "$(tm display -p -t "$pp" '#{pane_height}')/$(tm display -p -t "$bp" '#{pane_height}')" "$ph/$h"
CHECK
check "Five-row agent panes avoid negative head and tail counts" "$(COLUMNS=40 LINES=5 timeout 1 "$REPO/bin/ai-pane" "$run" agy 2>&1 | grep -c 'answered')" 1

# claude's own state (0.22.0): hooks only in this session (--settings), ai-claude-state → claude.status + @st + bell
cp=$(tm list-panes -t "$sess" -F '#{pane_id} #{@label}' | awk '$2=="CLAUDE"{print $1}')
check "Claude hooks.json contains five valid events" "$(python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))['hooks']))" "$run/hooks.json" 2>/dev/null)" 5
check "Claude launcher passes hooks.json with --settings" "$(grep -c -- "--settings .*hooks.json" "$run/orchestrator.sh")" 1
check "legacy adapter survives existing tmux server" "$(bash -c 'source <(sed -n "/^export /p" "$1"); printf "%s:%s" "$AI_SELF_IMPROVE" "$AI_SELF_IMPROVE_TIMEOUT"' _ "$run/orchestrator.sh")" '/test/legacy adapter.py:7'
check "built-in Qwen URL is not exported" "$(grep -c '^export QWEN_LOCAL_URL=' "$run/orchestrator.sh")" 0
check "Orchestrator permits delegation" "$(grep -c 'Do not delegate' "$run/orchestrator.md")" 0
check "Orchestrator delegates code and repository exploration" "$(grep -c 'Do not write code or explore the repository yourself' "$run/orchestrator.md")" 1
check "orchestrator: implementation delegated with --write" "$(grep -c 'ai-task --write --bg --role implementation codex' "$run/orchestrator.md")" 1
check "orchestrator: review of another worker" "$(grep -c 'Ask ANOTHER worker' "$run/orchestrator.md")" 1
eventually <<'CHECK'
check "claude: state running at startup (file + @st)" "$(cat "$run/claude.status")/$(tm display -p -t "$cp" '#{@st}')" running/running
CHECK
hook() { printf '%s' "$2" | TMUX="$(tm display -p '#{socket_path}'),0,0" TMUX_PANE="$cp" AI_RUN="$run" "$REPO/bin/ai-claude-state" "$1"; }
check "Stop rings the bell through terminalSequence" "$(hook Stop '{"hook_event_name":"Stop"}' | grep -c '"terminalSequence":"\\u0007"')" 1
eventually <<'CHECK'
check "Stop sets waiting status on the Claude pane" "$(tm display -p -t "$cp" '#{@st}')" waiting
CHECK
eventually <<'CHECK'
check "Stop → border '? needs you'" "$(tm display -p -t "$cp" '#{T:pane-border-format}' | grep -c '? needs you')" 1
CHECK
check "Stop displays claude attention in the status bar" "$(barp "$run" | grep -c '^claude ? ·')/$("$REPO/bin/ai-pane" --bar "$run" | grep -c "fg=$T_ATT\]claude ?")" 1/1
check "Notification permission_prompt → 'claude !'" "$(hook Notification '{"notification_type": "permission_prompt"}' >/dev/null; barp "$run" | grep -c '^claude ! ·')" 1
check "auth_success notifications preserve status" "$(hook Notification '{"notification_type": "auth_success"}' | wc -c)/$(cat "$run/claude.status")" 0/permission
eventually <<'CHECK'
check "UserPromptSubmit → running, without bell" "$(hook UserPromptSubmit '{}' | wc -c)/$(tm display -p -t "$cp" '#{@st}')" 0/running
CHECK
eventually <<'CHECK'
check "Bell reaches the client with bell-action any and visual-bell off" "$(tm show -v -t "$sess" bell-action)/$(tm show -v -t "$sess" visual-bell)" any/off
CHECK
eventually <<'CHECK'
check "drawer prefix g = popup git" "$(tm list-keys -T prefix g | grep -c 'display-popup.*lazygit')" 1
CHECK
eventually <<'CHECK'
check "Prefix e opens the shell popup" "$(tm list-keys -T prefix e | grep -c 'display-popup')" 1
CHECK
check "Status bar shows drawer keys" "$(barp "$run" 260 40 | grep -c '│ prefix y pin · b brief · t focus · u attention · o pane · g git · e shell · d detach $')" 1
# a 4-column pane: fold -w 0 used to kill both views (tput honours COLUMNS/LINES)
check "Four-column BRIEF avoids fold width errors" "$(COLUMNS=4 LINES=10 timeout 1 "$run/brief-view.sh" 2>&1 | grep -c 'illegal width')" 0
# 0.25.3: no .cur yet → the duration was the epoch ("29916629m51s"); a cwd with spaces left half of it in the command
plain() { sed 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/[[:space:]]*$//'; }
mkdir -p "$T/nocur"; echo running > "$T/nocur/agy.status"; : > "$T/nocur/agy.log"
check "Agent panes without .cur start elapsed time at zero" "$(COLUMNS=60 LINES=12 timeout 1 "$REPO/bin/ai-pane" "$T/nocur" agy 2>&1 | plain | grep -c 'task #0 · [0-9]s$')" 1
printf 'exec\n/bin/bash -lc '"'"'rg -n foo bin'"'"' in /work/x/my proj\n succeeded in 12ms:\nexec\n/bin/bash -lc "ls in /tmp" in /work/x\n succeeded in 1ms:\n' > "$T/nocur/agy.log"
printf '1\t%s\t0\n' "$(date +%s)" > "$T/nocur/agy.cur"
check "Agent panes preserve commands with spaces and quotes" "$(COLUMNS=60 LINES=14 timeout 1 "$REPO/bin/ai-pane" "$T/nocur" agy 2>&1 | plain | grep -c -e '✓ rg -n foo bin$' -e '✓ ls in /tmp$')" 2
check "Invalid color arguments use a muted footer without errors" "$(COLUMNS=60 LINES=12 timeout 1 "$REPO/bin/ai-pane" "$run" agy invalid 2>&1 | grep -c -e 'invalid' -e 'error' -e 'failure')" 0
check "Four-column agent panes avoid fold width errors" "$(COLUMNS=4 LINES=12 timeout 1 "$REPO/bin/ai-pane" "$run" agy 2>&1 | grep -c 'illegal width')" 0

for event in client-attached client-detached client-session-changed; do
  check "Session installs $event hook" "$(tm show-hooks -t "$sess" | grep -c "^$event")" 1
  if [ "$event" != client-session-changed ]; then
    check "No global $event hook" "$(tm show-hooks -g | grep -c "^$event.*session-state")" 0
  fi
done

# claude crashes (rc 3): the session stays until Enter, then closes; the conclusion still goes to memory
printf 'Test conclusion: found a bug, codex 1/1 confirmed, recommend a patch.\n' > "$run/conclusion.md"
TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
touch "$T/claude.quit"
eventually <<'CHECK'
check "Claude crashes preserve the session" "$(tm has-session -t "$sess" 2>/dev/null && echo yes || echo no)" yes
CHECK
eventually <<'CHECK'
check "Claude crash messages include rc in its pane" "$(tm capture-pane -p -t "$cp" | grep -c 'exited rc=3')" 1
CHECK
eventually <<'CHECK'
check "Focused crash reveals helper panes" "$(tm display -p -t "$cp" '#{window_zoomed_flag}')" 0
CHECK
eventually <<'CHECK'
check "Claude crash persists failed state" "$(cat "$run/claude.status"):$(tm show -pqv -t "$cp" @st)" failed:failed
CHECK
eventually <<'CHECK'
check "Claude crash includes saved run and worker count" "$(tm capture-pane -p -t "$cp" | grep -c -e 'Run saved:' -e 'helpers still running')" 2
CHECK
check "Crash defers connectors" "$(test -f "$T/aix.args" && echo yes || echo no)" no
tm send-keys -t "$cp" x
# Allow the ignored key to be processed, then wait for the persisted session state.
sleep 0.2
eventually <<'CHECK'
check "Other crash keys retain failed state" "$(cat "$run/claude.status"):$(tm display -p -t "$cp" '#{pane_dead}'):$(tm has-session -t "$sess" 2>/dev/null && echo yes || echo no)" failed:0:yes
CHECK
check "Other crash keys preserve session" "$(tm has-session -t "$sess" && echo yes)" yes
tm send-keys -t "$cp" r
eventually <<'CHECK'
check "Restart then second crash preserves failed screen" "$(cat "$run/claude.restarts" 2>/dev/null):$(cat "$run/claude.status")" 1:failed
CHECK
check "Restart reuses the same run" "$(grep -c -x -F "$run" "$run/claude.invocations")" 2
check "Restart does not run connectors" "$(test -f "$T/aix.args" && echo yes || echo no)" no
check "Restart receives exact recovery prompt and original flags" "$(python3 - "$run" "$(basename "$P")" <<'PYARGV'
from pathlib import Path
import sys
run = Path(sys.argv[1])
first = (run/'claude.argv.1').read_bytes().split(b'\0')[:-1]
second = (run/'claude.argv.2').read_bytes().split(b'\0')[:-1]
expected = [f"You were restarted after a crash. Read plan.md, verdicts.jsonl, and brief.md in {run}. Inspect worker statuses and collect active or unreported jobs through ai-wait before continuing.",
            '-n', 'team · '+sys.argv[2], '--append-system-prompt-file', str(run/'orchestrator.md'),
            '--settings', str(run/'hooks.json'), '--add-dir', str(run), '--allowedTools',
            'Bash(ai-task:*)', 'Bash(ai-wait:*)', 'Bash(ai-verdict:*)']
print(second == [s.encode() for s in expected] and first[1:] == second[1:] and b'--resume' not in second)
PYARGV
)" True
tm send-keys -t "$cp" Enter
eventually <<'CHECK'
check "Enter after crash closes session" "$(tm has-session -t "$sess" 2>/dev/null && echo yes || echo no)" no
CHECK
check "Close runs conclusion connector with original metadata" "$(grep -c -x -- remember "$T/aix.args"):$(grep -c -x -F -- "$(basename "$P")" "$T/aix.args"):$(grep -c -x -- team,ai-tiers "$T/aix.args"):$(sed -n '/^-i$/{n;p}' "$T/aix.args"):$(grep -c 'Test conclusion: found a bug' "$T/aix.args")" 1:1:1:6:1

# 0.25.1: a short window (24 rows) with two workers — the PLAN pane took one more halving and the last
# worker's split had no rows left: no pane for it, and its label landed on the previous worker's pane
printf '#!/bin/bash\nexit 0\n' > "$T/bin/codex"; chmod +x "$T/bin/codex"
mkdir -p "$T/home/.codex"; echo '{}' > "$T/home/.codex/auth.json"
tm new-session -d -s launch2 -x 200 -y 24 -c "$T" \
  "env -i NO_COLOR=1 AI_LAYOUT=classic AI_SANDBOX=0 AI_CLAUDE_WORKERS=0 HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" ai-team $(printf %q "$P"); $T/sleep-bin/sleep 30"
wait_pane launch2 "number = toggle"
tm send-keys -t launch2 Enter; wait_pane launch2 "roles:"; tm send-keys -t launch2 Enter; wait_pane launch2 "^   >"
# 0.25.3: a LONG brief on the short window — brief 12 + plan 4 left the helpers 3 and 1 rows
tm send-keys -t launch2 -l "$(for i in $(seq 150); do printf 'word%s ' "$i"; done)"; tm send-keys -t launch2 Enter
sess2=""; for _ in $(seq 20); do
  sess2=$(tm list-sessions -F '#{session_name}' 2>/dev/null | grep '^ai-pr-' | head -1)
  [ -n "$sess2" ] && break; sleep 0.1
done
eventually <<'CHECK'
check "NO_COLOR leaves popup style at default" "$(tm show -Av -t "$sess2" popup-style)" "$(tm show -gv popup-style)"
CHECK
eventually <<'CHECK'
check "NO_COLOR leaves popup border at default" "$(tm show -Av -t "$sess2" popup-border-style)" "$(tm show -gv popup-border-style)"
CHECK
eventually <<'CHECK'
check "sess2 setup labels PLAN" "$(tm list-panes -t "$sess2" -F '#{@label}' | grep -c '^PLAN')" 1
CHECK
eventually <<'CHECK'
check "window short: list + detail, without pane per worker" "$(tm list-panes -t "$sess2" -F '#{pane_id}' | wc -l)" 5
CHECK
hts() { tm list-panes -t "$sess2" -F '#{@label} #{pane_height}' | awk -v l="$1" '$1 == l { print $NF }'; }
eventually <<'CHECK'
check "window short: BRIEF 1 PLAN 4 TEAM 3" "$(hts BRIEF):$(hts PLAN):$(hts TEAM)" "1:4:3"
CHECK
tm resize-window -t "$sess2" -x 200 -y 50
eventually <<'CHECK'
check "enlarged: BRIEF remains 1 PLAN 4" "$(hts BRIEF):$(hts PLAN)" "1:4"
CHECK
tm resize-window -t "$sess2" -x 200 -y 24
eventually <<'CHECK'
check "Shrinking the window preserves the roster" "$(hts TEAM)" 3
CHECK

# 0.25.4: the CLAUDE pane closed under the orchestrator (prefix x) — the session with brief, plan and helpers
# used to stay behind; and a window too short for BRIEF/PLAN labelled and split the pane the user was in
cp2=$(tm list-panes -t "$sess2" -F '#{pane_id} #{@label}' | awk '$2=="CLAUDE"{print $1}')
eventually <<'CHECK'
check "Immediate Claude crash survives pane initialization" "$(tm show -pqv -t "$cp2" @st)" failed
CHECK
tm kill-pane -t "$cp2"
eventually <<'CHECK'
check "Closing CLAUDE closes the team session" "$(tm has-session -t "=$sess2" 2>/dev/null && echo yes || echo no)" no
CHECK
for short_workers in 0 2; do
tm new-session -d -s launch4 -x 200 -y 5 -c "$T" \
  "env -i AI_LAYOUT=classic AI_SANDBOX=0 AI_CLAUDE_WORKERS=$short_workers HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" ai-team $(printf %q "$P"); $T/sleep-bin/sleep 30"
wait_pane launch4 "number = toggle"
tm send-keys -t launch4 Enter; wait_pane launch4 "roles:"; tm send-keys -t launch4 Enter; wait_pane launch4 "^   >"
tm send-keys -t launch4 -l "short brief"; tm send-keys -t launch4 Enter
eventually <<'CHECK'
check "Five-row window ($short_workers workers) rejects team startup" "$(tm list-sessions -F '#{session_name}' | grep -c '^ai-pr-')" 0
CHECK
eventually <<'CHECK'
check "Five-row window ($short_workers workers) preserves the launch pane" "$(tm list-panes -t launch4 -F '#{@label}' | tr '\n' '|')" "|"
CHECK
eventually <<'CHECK'
check "Five-row window ($short_workers workers) reports a clear error" "$(tm capture-pane -p -t launch4 | grep -c 'window too short for panel')" 1
CHECK
eventually <<'CHECK'
check "Five-row window ($short_workers workers) names the pane and run" "$(tm capture-pane -p -J -t launch4 | grep -Ec 'window too short for panel [^ ]+ — enlarge the terminal \(run: .+\)')" 1
CHECK
tm kill-session -t launch4

done

# 0.25.3: `/` has no project name; a tmux session of the same name is already alive; manual roles through fzf
"$REPO/bin/ai-team" / </dev/null >/dev/null 2>&1; check "ai-team / → rc 1" "$?" 1
if command -v fzf >/dev/null; then
  now=$(date +%s)
  for i in $(seq 0 14); do tm new-session -d -s "ai-pr--touch-PWNED-oj-$(date -d "@$((now + i))" +%H%M%S)" "$T/sleep-bin/sleep 40"; done
  tm new-session -d -s launch3 -x 200 -y 50 -c "$T" \
    "env -i AI_LAYOUT=classic AI_SANDBOX=0 AI_CLAUDE_WORKERS=0 HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" ai-team $(printf %q "$P"); $T/sleep-bin/sleep 30"
  wait_pane launch3 "number = toggle"
  tm send-keys -t launch3 Enter; wait_pane launch3 "roles:"; tm send-keys -t launch3 -l m; tm send-keys -t launch3 Enter
  wait_pane launch3 "role codex >"
  tm send-keys -t launch3 -l "xyzzy specialty"; tm send-keys -t launch3 Enter   # codex: no role matches
  wait_pane launch3 "role agy >"
  tm send-keys -t launch3 Escape                                                          # agy: Esc
  wait_pane launch3 "^   >"
  tm send-keys -t launch3 -l "short brief"; tm send-keys -t launch3 Enter
  sess3=""; for _ in $(seq 20); do
    sess3=$(tm list-sessions -F '#{session_name}' 2>/dev/null | grep '^ai-pr-.*-2$' | head -1)
    [ -n "$sess3" ] && break; sleep 0.1
  done
  run3=$(find "$T/home/.ai-runs" -mindepth 2 -maxdepth 2 -type d | sort | tail -1)
  check "Manual roles accept unmatched text; Esc selects auto" "$(tr '\n' '|' < "$run3/team.env")" "AI_SANDBOX=0|AI_LAYOUT=classic|codex=xyzzy specialty|agy=auto|"
  check "Duplicate tmux session names receive suffix -2" "$([ -n "$sess3" ] && echo yes || echo no)" yes
  eventually <<'CHECK'
check "Existing sessions keep their pane and label" "$(tm list-panes -t "=${sess3%-2}" -F '#{@label}' 2>/dev/null | tr '\n' '|')" "|"
CHECK
else
  echo "  --    fzf missing: manual roles and duplicate sessions were not tested"
fi

# 0.25.5: a project name with a control character — %q wrote the run dir as $'…' and the /bin/sh behind the
# resize hook answered 127: the heights were never recomputed
PT="$T/with"$'\t'"tab"; mkdir -p "$PT"
# through a bash script: the pane command is read by tmux's default-shell, and a /bin/sh there cannot read the
# $'…' that %q writes for a tab — that would test the harness, not ai-team
printf '#!/bin/bash\nexec ai-team %q\n' "$PT" > "$T/launch5.sh"; chmod +x "$T/launch5.sh"
tm new-session -d -s launch5 -x 200 -y 50 -c "$T" \
  "env -i AI_LAYOUT=classic AI_SANDBOX=0 AI_CLAUDE_WORKERS=0 HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" $T/launch5.sh; $T/sleep-bin/sleep 30"
wait_pane launch5 "number = toggle"
tm send-keys -t launch5 Enter; wait_pane launch5 "roles:"; tm send-keys -t launch5 Enter; wait_pane launch5 "^   >"
tm send-keys -t launch5 -l "short brief"; tm send-keys -t launch5 Enter
sess5=""; for _ in $(seq 20); do
  sess5=$(tm list-sessions -F '#{session_name}' 2>/dev/null | grep '^ai-with-tab-' | head -1)
  [ -n "$sess5" ] && break; sleep 0.1
done
# the session exists before its panes and its hook do: wait for the hook, the last thing ai-team installs of the two
for _ in $(seq 30); do tm show-hooks -t "$sess5" 2>/dev/null | grep -q window-resized && break; sleep 0.1; done
rd5=$(find "$T/home/.ai-runs" -mindepth 1 -maxdepth 1 -type d -name 'with-tab-*' | head -1)
check "Project names containing TAB produce safe hashed run paths" "$([ -n "$sess5" ] && echo yes || echo no):$([ -n "$rd5" ] && echo yes || echo no):$([ -d "$T/home/.ai-runs/with-tab" ] && echo yes || echo no)" "yes:yes:no"
pp5=$(tm list-panes -t "$sess5" -F '#{pane_id} #{@label}' | awk '$2=="PLAN"{print $1}')
# Only codex + agy are stubbed here; qwen/curl stubs are installed below.
# Keep three PLAN rows at short heights so adjacent steps remain visible.
tm resize-window -t "$sess5" -x 200 -y 16
for _ in $(seq 20); do [ "$(tm display -p -t "$pp5" '#{pane_height}')" = 3 ] && break; sleep 0.1; done
eventually <<'CHECK'
check "TAB project resize hook selects three plan rows at height 16" "$(tm display -p -t "$pp5" '#{pane_height}')" 3
CHECK
tm resize-window -t "$sess5" -x 200 -y 30
for _ in $(seq 20); do [ "$(tm display -p -t "$pp5" '#{pane_height}')" = 4 ] && break; sleep 0.1; done
eventually <<'CHECK'
check "TAB project resize hook restores four plan rows at height 30" "$(tm display -p -t "$pp5" '#{pane_height}')" 4
CHECK
tm kill-session -t "$sess5" 2>/dev/null

# Five helpers fit in a normal terminal; workers disabled in legacy fixtures above.
rm -f "$T/claude.quit"
printf '#!/bin/bash\nexit 0\n' > "$T/bin/qwen"
printf '#!/bin/bash\nexit 0\n' > "$T/bin/curl"
chmod +x "$T/bin/qwen" "$T/bin/curl"
tm list-sessions -F '#{session_name}' > "$T/old-sessions"
tm new-session -d -s launch-workers -x 200 -y 50 -c "$T" \
  "env -i AI_LAYOUT=classic AI_SANDBOX=0 AI_CLAUDE_WORKERS=2 HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" ai-team $(printf %q "$P"); $T/sleep-bin/sleep 30"
wait_pane launch-workers "number = toggle"
tm send-keys -t launch-workers Enter; wait_pane launch-workers "roles:"
tm send-keys -t launch-workers Enter; wait_pane launch-workers "^   >"
tm send-keys -t launch-workers -l 'five helpers'; tm send-keys -t launch-workers Enter
for _ in $(seq 100); do
ws=$(tm list-sessions -F '#{session_name}' | grep '^ai-pr-' | grep -v -F -x -f "$T/old-sessions" | head -1)
[ -n "$ws" ] && break; sleep 0.1
done
eventually <<'CHECK'
check "ws setup labels PLAN" "$(tm list-panes -t "$ws" -F '#{@label}' | grep -c '^PLAN')" 1
CHECK
eventually <<'CHECK'
check "Five workers use five total panes" "$(tm list-panes -t "$ws" -F '#{pane_id}' | wc -l)" 5
CHECK
wl=$(tm list-panes -t "$ws" -F '#{pane_id} #{@label}' | awk '$2=="TEAM"{print $1}')
wd=$(tm list-panes -t "$ws" -F '#{pane_id} #{@label}' | awk '$2=="DETAIL"{print $1}')
wr=$(find "$T/home/.ai-runs" -name team.env -printf '%T@ %h\n' | sort -nr | head -1 | cut -d' ' -f2-)
# A real client, inside a pane of another session: send-keys into a team pane goes to its program and never
# reaches the key tables or the prompt, and without a client there is no status line to read.
tm new-session -d -s client -x 200 -y 50 "env -u TMUX tmux -L $SOCK attach -t $ws"
keys() { tm send-keys -t client "$@"; }
prefix=$(tm show -gv prefix)   # the private server still reads ~/.tmux.conf: the prefix need not be prefix
pin() { tm show -wqv -t "$ws" @team_pin; }
focused() { tm show -wqv -t "$ws" @team_focus; }
lw=$(tm show -v -t "$ws" status-right | sed -n 's/.*#{window_width} \([0-9]*\)).*/\1/p')
lbl_of() { tm list-panes -t "$ws" -F '#{pane_id} #{@label}' | awk -v l="$1" '$2 == l { print $1 }'; }
heights() { printf '%s:%s:%s:%s' "$(tm display -p -t "$(lbl_of BRIEF)" '#{pane_height}')" \
  "$(tm display -p -t "$(lbl_of PLAN)" '#{pane_height}')" "$(tm display -p -t "$wl" '#{pane_height}')" "$(tm display -p -t "$wd" '#{pane_height}')"; }
# Height budget: compact BRIEF/PLAN, header and attention capacity in TEAM.
expect() {
  local b=1 p=4 l=$(( $2+1 )) m=$(( $2+1 < 3 ? $2+1 : 3 )) d
  d=$(( $1-4-b-p-l ))
  while [ "$d" -lt 6 ] && [ "$p" -gt 3 ]; do p=$((p-1)); d=$((d+1)); done
  while [ "$d" -lt 6 ] && [ "$l" -gt "$m" ]; do l=$((l-1)); d=$((d+1)); done
  echo "$b:$p:$l:$d"
}
# Matrix drives the real generated layout, renderer and pin binding, preserving registry order.
for count in 3 5 7; do
  printf 'codex=implementare\nagy=cercetare\nqwen=teste\n' > "$wr/team.env"
  for ((i=1; i<=count-3; i++)); do printf 'w%s=review\n' "$i" >> "$wr/team.env"; done
  for a in $(cut -d= -f1 "$wr/team.env"); do echo idle > "$wr/$a.status"; done
  for size in 209x50 160x40 120x30; do
    width=${size%x*}; height=${size#*x}
    # Match terminal dimensions: one row belongs to status.
    tm resize-window -t "$ws" -x "$width" -y "$((height-1))"
    # layout.sh normally captures count at launch; matrix updates only its fixture count.
    sed -i "1,3s/; n=[0-9]*\$/; n=$count/" "$wr/layout.sh"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$wr/layout.sh"
    eventually <<'CHECK'
check "$count agents $size: heights" "$(heights)" "$(expect "$((height-1))" "$count")"
CHECK
    eventually <<'CHECK'
check "$count agents $size: one row each, idle explicit" "$(tm capture-pane -p -t "$wl" | grep -c 'idle')" "$count"
CHECK
    eventually <<'CHECK'
check "$count agents $size: fixed registry order" "$(tm capture-pane -p -t "$wl" | awk '{for(i=1;i<=NF;i++) if($i ~ /^(codex|agy|qwen|w[1-4])$/) printf "%s ",$i}')" "$(cut -d= -f1 "$wr/team.env" | tr '\n' ' ')"
CHECK
    eventually <<'CHECK'
check "$count agents $size: table header" "$(tm capture-pane -p -t "$wl" | grep -c '^    AGENT')" 1
CHECK
    eventually <<'CHECK'
check "$count agents $size: auto-focus marker" "$(tm capture-pane -p -t "$wl" | grep -c "▸ . $(focused)")" 1
CHECK
    echo failed > "$wr/codex.status"; echo stalled > "$wr/agy.status"
    bar=$(barp "$wr" "$width" "$lw")
    check "$count agents $size: complete attention at left" "$(printf '%s' "$bar" | grep -c '^codex ✗ failed · agy ! stalled'):$(( $(chars "$bar") <= width - lw ))" '1:1'
    echo idle > "$wr/codex.status"; echo idle > "$wr/agy.status"
  done
  eventually <<'CHECK'
check "$count agents: pin key installed" "$(tm list-keys -T prefix y | grep -c 'command-prompt.*@team_pin')" 1
CHECK
  eventually <<'CHECK'
check "$count agents: status line drawn for the client" "$(tm capture-pane -p -t client | tail -1 | grep -c 'claude .*prefix y pin')" 1
CHECK
  keys "$prefix" y; keys -l agy; keys Enter
  for _ in {1..30}; do
    tm capture-pane -p -t "$wl" | grep -q "▸ . agy" && break
    sleep 0.1
  done
  eventually <<'CHECK'
check "$count agents: followed marker" "$(tm capture-pane -p -t "$wl" | grep -c '▸ . agy')" 1
CHECK
  eventually <<'CHECK'
check "$count agents: key pins chosen agent" "$(pin):$(focused)" agy:agy
CHECK
  echo running > "$wr/codex.status"; printf 'activity while pinned\n' >> "$wr/codex.log"
  eventually <<'CHECK'
rendered=$(tm capture-pane -p -t "$wl")
check "$count agents: pinned roster renders newer activity" "$(grep -c '^  ● codex ' <<<"$rendered")" 1 &&
check "$count agents: pin holds against newer activity" "$(focused)" agy
CHECK
  echo idle > "$wr/codex.status"
  keys "$prefix" y; keys Enter
  eventually <<'CHECK'
check "$count agents: empty prompt releases pin" "$(pin):$(focused)" :codex
CHECK
  echo running > "$wr/codex.status"; echo running > "$wr/agy.status"
  printf 'focus codex\n' >> "$wr/codex.log"
  eventually <<'CHECK'
check "$count agents: auto follows latest activity" "$(tm show -wv -t "$ws" @team_focus)" codex
CHECK
  # Switch once, then immediately publish another agent's activity: dwell must hold. No fixed sleeps against
  # the panel's 1s tick: wait for the switch, then sample the focus for 3s (well inside the 5s dwell), then
  # wait (bounded) for the switch back.
  printf 'focus agy\n' >> "$wr/agy.log"
  # The renderer compares whole-second mtimes; make activity order explicit.
  touch -d "@$(( $(stat -c %Y "$wr/codex.log") + 1 ))" "$wr/agy.log"
  for _ in $(seq 50); do [ "$(focused)" = agy ] && break; sleep 0.2; done
  printf 'codex newer\n' >> "$wr/codex.log"
  touch -d "@$(( $(stat -c %Y "$wr/agy.log") + 1 ))" "$wr/codex.log"
  # Count elapsed time, not sleeps: tmux commands also take time under CPU load.
  dwell_end=$(( ${EPOCHREALTIME/./} + 3000000 ))
  seen=""
  while (( ${EPOCHREALTIME/./} < dwell_end )); do
    sample=$(focused)
    (( ${EPOCHREALTIME/./} < dwell_end )) || break
    seen+="$sample "
    sleep 0.2
  done
  check "$count agents: minimum dwell prevents flicker" "$(tr ' ' '\n' <<<"$seen" | sort -u | tr -d '\n')" agy
  for _ in $(seq 50); do [ "$(focused)" = codex ] && break; sleep 0.2; done
  eventually <<'CHECK'
check "$count agents: auto switches after dwell" "$(focused)" codex
CHECK

done

# --- review of the "lista + focus" screen: one regression per blocker ---
team() {  # <n>: the first n agents of the registry, all idle
  printf 'codex=implementare\nagy=cercetare\nqwen=teste\nw1=review\nw2=review\nw3=review\nw4=review\n' | head -n "$1" > "$wr/team.env"
  for a in codex agy qwen w1 w2 w3 w4; do echo idle > "$wr/$a.status"; done
}
alive() { tm list-panes -t "$ws" -F '#{pane_id}' | grep -cx -- "$1"; }
size() {  # <cols> <rows> <agents>: layout for that window, as the resize hook does it
  sed -i "1,3s/; n=[0-9]*\$/; n=$3/" "$wr/layout.sh"
  tm resize-window -t "$ws" -x "$1" -y "$2"
  TMUX="$(tm display -p '#{socket_path}'),0,0" "$wr/layout.sh"
}
# Claude attention changes without a resize: reserve both action rows, keep every agent.
team 7; size 209 49 7
# Resize during zoom with unchanged ACT NOW must recover after unzoom.
echo running > "$wr/claude.status"
tm resize-pane -Z -t "$wd"
tm resize-window -t "$ws" -x 160 -y 25
eventually <<'CHECK'
check "resize with unchanged ACT NOW preserves zoom" "$(tm display -p -t "$wd" '#{window_zoomed_flag}')" 1
CHECK
tm resize-pane -Z -t "$wd"
eventually <<'CHECK'
check "resize during zoom recovers TEAM/DETAIL/PLAN/BRIEF" "$(tm display -p -t "$wl" '#{pane_height}'):$(tm display -p -t "$wd" '#{pane_height}'):$(tm display -p -t "$(lbl_of PLAN)" '#{pane_height}'):$(tm display -p -t "$(lbl_of BRIEF)" '#{pane_height}')" "8:8:4:1"
CHECK
size 209 49 7
# ACT NOW and resize hooks preserve human zoom; transition applies after unzoom.
echo running > "$wr/claude.status"
tm resize-pane -Z -t "$wd"
echo waiting > "$wr/claude.status"
TMUX="$(tm display -p '#{socket_path}'),0,0" "$wr/layout.sh"
eventually <<'CHECK'
check "ACT NOW preserves DETAIL zoom" "$(tm display -p -t "$wd" '#{window_zoomed_flag}')" 1
CHECK
echo running > "$wr/claude.status"
eventually <<'CHECK'
check "ACT NOW disappearance preserves zoom" "$(tm display -p -t "$wd" '#{window_zoomed_flag}')" 1
CHECK
echo waiting > "$wr/claude.status"
tm resize-window -t "$ws" -x 208
eventually <<'CHECK'
check "resize hook preserves zoom" "$(tm display -p -t "$wd" '#{window_zoomed_flag}')" 1
CHECK
tm resize-pane -Z -t "$wd"
eventually <<'CHECK'
check "ACT NOW applies after unzoom" "$(tm display -p -t "$wl" '#{pane_height}')" 10
CHECK
echo running > "$wr/claude.status"
for state in waiting permission running; do
  echo "$state" > "$wr/claude.status"
  target=10; [ "$state" != running ] || target=8
  for _ in $(seq 30); do
    [ "$(tm display -p -t "$wl" '#{pane_height}')" = "$target" ] && break
    sleep 0.2
  done
  action_count=1; action_pattern='ACT NOW · claude needs you'
  case "$state" in
    permission) action_pattern='ACT NOW · claude approve' ;;
    running) action_count=0; action_pattern='ACT NOW' ;;
  esac
  eventually <<'CHECK'
check "ACT NOW $state renders before the next transition" "$(tm capture-pane -p -t "$wl" | grep -c "$action_pattern")" "$action_count"
CHECK
  eventually <<'CHECK'
check "ACT NOW $state without resize: heights" "$(heights)" "1:4:$target:$((40-target))"
CHECK
  eventually <<'CHECK'
check "ACT NOW $state without resize: all seven agents" "$(tm capture-pane -p -t "$wl" | grep -c 'idle')" 7
CHECK
done
# [5] short windows: TEAM never gets more rows than agents, DETAIL keeps what the rule gives it
for n in 1 2 7; do
  team "$n"
  for H in 18 16 15; do
    size 160 "$H" "$n"
    eventually <<'CHECK'
check "Short window H=$H, $n agents: heights include the TEAM header" "$(heights)" "$(expect "$H" "$n")"
CHECK
  done
done
# folding: 7 agents in 4 rows including the header — idle agents in one row, then attention order behind "+k"
team 7; size 160 18 7
eventually <<'CHECK'
check "Folded roster shows seven idle agents on one line" "$(tm capture-pane -p -t "$wl" | grep -c '7 idle · codex agy qwen')" 1
CHECK
echo failed > "$wr/codex.status"; echo stalled > "$wr/agy.status"; echo running > "$wr/qwen.status"; echo running > "$wr/w1.status"
eventually <<'CHECK'
check "Folded roster shows failed and stalled agents before the remainder" "$(tm capture-pane -p -t "$wl" | sed -n '2{/[✗▸] codex/p};3{/[!▸] agy/p};4{/^  +5 · qwen w1 w2 w3 w4/p}' | wc -l)" 3
CHECK
# ~70 columns: no row of the list wraps (a wrapped row starts anywhere but at the marker column)
team 7; printf 'a very long activity line %.0s' $(seq 10) >> "$wr/codex.log"; echo running > "$wr/codex.status"
tm resize-window -t client -x 70 -y 31; size 70 30 7
eventually <<'CHECK'
check "Narrow roster lines do not wrap" "$(tm capture-pane -p -t "$wl" | grep -c .):$(tm capture-pane -p -t "$wl" | sed '/^$/d' | grep -vc -e '^  ' -e '^[○●!✓✗…▸] ')" 8:0
CHECK
tm set -w -t "$ws" @team_pin qwen  # keep completion unseen for both width/count assertions
echo failed > "$wr/codex.status"; echo stalled > "$wr/agy.status"
# [3] the bar: wordmark + project from status-left, who needs the user even at 70 columns, never wider
sl=$(tm capture-pane -p -t client | tail -1)
eventually <<'CHECK'
sl=$(tm capture-pane -p -t client | tail -1); check "Narrow status bar preserves wordmark, project and attention" "$(grep -c 'ai-tiers  team · pr' <<<"$sl"):$(grep -c 'codex ✗' <<<"$sl"):$(grep -c 'agy !' <<<"$sl")" 1:1:1
CHECK
check "Narrow status bar stays within available width" "$(( $(chars "$(barp "$wr" 70 "$lw")") <= 70 - lw ))" 1
check "Wide status bar shows information, unseen count and keys" "$(printf -- '- [x] a\n- [ ] b\n' > "$wr/plan.md"; mkdir -p "$wr/jobs/qwen.t"; date +%s > "$wr/jobs/qwen.t/submitted"; barp "$wr" 260 "$lw" | grep -cE '^codex ✗ failed · agy ! stalled · claude . · [1-9][0-9]* unseen · 0 working · 1 queued · plan [0-9]*/[0-9]* · [0-9]* tasks? · [0-9]* verdicts? · [0-9]* min │ prefix y pin · b brief · t focus · u attention · o pane · g git · e shell · d detach $')" 1
check "bar: colors of attention" "$("$REPO/bin/ai-pane" --bar "$wr" 209 "$lw" | grep -o "fg=$T_BAD\\]codex ✗\|fg=$T_ATT\\]agy !\|fg=$T_HINT\\] prefix y" | wc -l)" 3
check "bar: another skin, other colors (catppuccin)" "$(AI_THEME=catppuccin "$REPO/bin/ai-pane" --bar "$wr" 209 "$lw" | grep -o 'fg=#F38BA8\]codex ✗\|fg=#F9E2AF\]agy !' | wc -l)" 2
tm resize-window -t client -x 200 -y 50; size 120 29 7
eventually <<'CHECK'
check "Queue markers appear beside the waiting agent" "$(tm capture-pane -p -t "$wl" | grep -c 'qwen .*queued .*+1')" 1
CHECK
rm -rf "$wr/jobs"
# Finish the previous pin transition before publishing the next DETAIL fixture.
eventually <<'CHECK'
check "DETAIL renders qwen before replacing codex task data" "$(focused):$(tm display -p -t "$wd" '#{@label}' | grep -c 'DETAIL · qwen')" qwen:1
CHECK
# [8] DETAIL at 6 rows: one line of the task, state + reason, footer; agent colour; no "task #0 · -"
printf 'Fix the parser bug and add a regression test for empty and very long inputs' > "$wr/codex.prompt"
printf '9\t%s\t0\n' "$(date +%s)" > "$wr/codex.cur"; printf '\n✗ TASK #9 failed (timeout 600s)\n' >> "$wr/codex.log"
tm set -w -t "$ws" @team_pin codex
tm resize-pane -t "$wd" -y 6
dt=$(tm capture-pane -p -t "$wd")
eventually <<'CHECK'
dt=$(tm capture-pane -p -t "$wd"); check "Six-row DETAIL displays prompt, status, reason and footer" "$(tm display -p -t "$wd" '#{pane_height}'):$(grep -c '^  Fix the parser bug' <<<"$dt"):$(grep -c '✗ failed · timeout 600s' <<<"$dt"):$(tail -1 <<<"$dt" | grep -c 'prefix z zoom')" 6:1:1:1
CHECK
# Force answer overflow; zoom hint belongs only to the pinned footer.
printf 'done\n' > "$wr/codex.status"
printf 'overflow line %s\n' {1..30} > "$wr/codex.last.md"
dt=$(tm capture-pane -p -t "$wd")
eventually <<'CHECK'
dt=$(tm capture-pane -p -t "$wd"); check "DETAIL overflow displays one zoom hint" "$(grep -c 'more lines' <<<"$dt"):$(grep -o 'prefix z zoom' <<<"$dt" | wc -l)" 1:1
CHECK
eventually <<'CHECK'
dt=$(tm capture-pane -p -t "$wd"); check "DETAIL uses agent border colors without an auto role label" "$(tm display -p -t "$wd" '#{@color}'):$(grep -c 'role: auto' <<<"$dt")" "$T_CODEX:0"
CHECK
rm -f "$wr/w2.cur" "$wr/w2.tasks"; tm set -w -t "$ws" @team_pin w2
eventually <<'CHECK'
check "DETAIL without task: label without 'task #0' / ' · -'" "$(tm display -p -t "$wd" '#{@label}')" "DETAIL · w2 · idle · review"
CHECK
# [1] the pin prompt: quotes typed at it stay text, nothing runs; a pin that is no agent = no pin
for inj in "x'; run-shell 'touch $T/PWN1'; #" "x\"; run-shell \"touch $T/PWN2\"; #"; do
  keys "$prefix" y; keys -l "$inj"; keys Enter
  eventually <<'CHECK'
check "Typed quotes cannot execute commands ($inj)" "$([ -e "$T/PWN1" ] || [ -e "$T/PWN2" ] && echo yes || echo no):$(pin)" "no:$inj"
CHECK
  eventually <<'CHECK'
check "Invalid pin text does not pin an agent" "$(alive "$wd"):$(focused | grep -cx 'codex\|agy\|qwen\|w[1-4]')" 1:1
CHECK
done
# [2] a pin with spaces, then an empty team.env: the DETAIL panel stays alive
tm set -w -t "$ws" @team_pin 'codex agy'
eventually <<'CHECK'
check "Multiple-agent pins keep DETAIL alive without pinning" "$(alive "$wd"):$(focused)" 1:codex
CHECK
tm set -wu -t "$ws" @team_pin; : > "$wr/team.env"
eventually <<'CHECK'
check "Empty team.env keeps DETAIL alive without drawing agents" "$(alive "$wd"):$(tm capture-pane -p -t "$wd" | grep -c 'no team')" 1:1
CHECK
team 7
# [6] a role with escape sequences / control characters: never raw in the list or on the border
printf 'rev\033[2J\033]0;X\007iew\n' > "$wr/codex.role"; tm set -w -t "$ws" @team_pin codex
eventually <<'CHECK'
check "Roles containing ESC are sanitized in labels and roster" "$(tm display -p -t "$wd" '#{@label}' | LC_ALL=C grep -c -e $'\033' -e $'\007' -e '\\033'):$(tm capture-pane -p -t "$wl" | grep -c '^  ○ agy')" 0:1
CHECK
mkdir -p "$T/esc"; printf 'codex=x\n' > "$T/esc/team.env"; echo idle > "$T/esc/codex.status"; printf 'rev\033[2Jiew\n' > "$T/esc/codex.role"
check "Roles cannot send raw escape sequences to the terminal" "$(COLUMNS=80 LINES=5 timeout 1.5 "$REPO/bin/ai-pane" --roster "$T/esc" 2>&1 | grep -c $'\033\\[2J')" 0
rm -f "$wr/codex.role"
# [7] .cur / .status read half-written: no huge duration, no crash
printf '5' > "$wr/codex.cur"; echo running > "$wr/codex.status"; : > "$wr/agy.status"; printf '7\tabc\t' > "$wr/agy.cur"
eventually <<'CHECK'
rendered=$(tm capture-pane -p -t "$wl")
check "Partial .cur fixture renders task #5" "$(grep -c 'codex .*#5' <<<"$rendered")" 1 &&
check "Partial .cur files do not produce huge elapsed times" "$(grep -cE '[0-9]{4,}m' <<<"$rendered")" 0
CHECK
tm set -w -t "$ws" @team_pin agy
eventually <<'CHECK'
check "Empty status means idle and keeps DETAIL alive" "$(alive "$wd"):$(alive "$wl"):$(tm display -p -t "$wd" '#{@label}' | grep -c '· idle ·')" 1:1:1
CHECK
tm set -wu -t "$ws" @team_pin
eventually <<'CHECK'
check "Prefix u installs attention navigation on the current window" "$(tm list-keys -T prefix u | grep -c 'run-shell.*@team_jump.*window_id')" 1
CHECK
# Completion acknowledgement belongs to the rendered task, not a roster redraw.
team 7
tm resize-window -t client -x 240 -y 60
size 240 60 7
tm set -w -t "$ws" @team_pin qwen
for a in codex agy; do printf '91\t%s\t0\n' "$(date +%s)" > "$wr/$a.cur"; done
echo "done" > "$wr/codex.status"; echo failed > "$wr/agy.status"
eventually <<'CHECK'
check "Completed tasks receive unseen markers" "$(tm capture-pane -p -t "$wl" | grep -c -e 'new answer' -e 'failed · not seen')" 2
CHECK
check "Status bar counts unseen results" "$(barp "$wr" 240 0 | grep -c '2 unseen')" 1
tm resize-window -t "$ws" -x 239 -y 60
eventually <<'CHECK'
check "Unseen markers survive redraws" "$(tm capture-pane -p -t "$wl" | grep -c -e 'new answer' -e 'failed · not seen')" 2
CHECK
keys "$prefix" u
eventually <<'CHECK'
check "Attention navigation prioritizes failed tasks" "$(pin):$(focused)" agy:agy
CHECK
eventually <<'CHECK'
check "Displayed results lose unseen markers" "$(tm capture-pane -p -t "$wl" | grep -c -e 'new answer' -e 'failed · not seen')" 1
CHECK
echo stalled > "$wr/w1.status"; echo stalled > "$wr/w2.status"
keys "$prefix" u
eventually <<'CHECK'
check "Attention navigation selects done after failed" "$(pin):$(tm show -wqv -t "$ws" @team_attention):$(focused)" codex:codex:codex
CHECK
eventually <<'CHECK'
check "Done result is acknowledged before the next attention action" "$(cat "$wr/codex.91.seen" 2>/dev/null)" "$(stat -c %.9Y "$wr/codex.status")"
CHECK
keys "$prefix" u
eventually <<'CHECK'
check "Attention navigation selects stalled after done" "$(pin):$(tm show -wqv -t "$ws" @team_attention):$(focused)" w1:w1:w1
CHECK
keys "$prefix" u
eventually <<'CHECK'
check "Attention navigation selects the second stalled agent" "$(pin):$(tm show -wqv -t "$ws" @team_attention):$(focused)" w2:w2:w2
CHECK
keys "$prefix" u
eventually <<'CHECK'
check "Attention navigation cycles stalled agents" "$(pin):$(tm show -wqv -t "$ws" @team_attention):$(focused)" w1:w1:w1
CHECK
echo idle > "$wr/w1.status"; echo idle > "$wr/w2.status"; before=$(pin):$(focused)
keys "$prefix" u
eventually <<'CHECK'
check "without attention: message" "$(tm capture-pane -p -t client | grep -c 'No agent needs attention')" 1
CHECK
eventually <<'CHECK'
check "without attention: focus intact" "$(pin):$(focused)" "$before"
CHECK
check "Status bar hides zero unseen counts" "$(barp "$wr" 240 0 | grep -c unseen)" 0
printf '\033[2Jinvalid 999999999999999999999999999999999999\n' > "$wr/agy.91.seen"
eventually <<'CHECK'
check "Corrupt state keeps panes alive and results unseen" "$(alive "$wl"):$(alive "$wd"):$(tm capture-pane -p -t "$wl" | grep -c 'agy .*failed · not seen')" 1:1:1
CHECK
tm set -w -t "$ws" @team_pin agy
eventually <<'CHECK'
check "Displaying results repairs corrupt acknowledgements" "$(grep -cE '^[0-9]+[.][0-9]{9}$' "$wr/agy.91.seen")" 1
CHECK
# Observe the acknowledged render before corrupting it again; a valid file alone
# can precede the renderer's next snapshot.
eventually <<'CHECK'
check "Acknowledged DETAIL state settles before repeated corruption" "$(tm display -p -t "$wd" '#{@label}' | grep -c 'DETAIL · agy .*failed ·'):$(tm display -p -t "$wd" '#{@label}' | grep -c 'not seen')" 1:0
CHECK
printf 'corrupt\n' > "$wr/agy.91.seen"
eventually <<'CHECK'
check "Unchanged focus repairs acknowledgements after corruption" "$(grep -cE '^[0-9]+[.][0-9]{9}$' "$wr/agy.91.seen")" 1
CHECK
# Another task on the same agent must not inherit the acknowledgement.
printf '92\t%s\t0\n' "$(date +%s)" > "$wr/codex.cur"
echo "done" > "$wr/codex.status"
eventually <<'CHECK'
check "New tasks ignore old acknowledgements" "$(tm capture-pane -p -t "$wl" | grep -c 'codex .*new answer')" 1
CHECK
printf 'last activity for auto\n' >> "$wr/codex.log"
tm set -wu -t "$ws" @team_pin
eventually <<'CHECK'
check "Auto focus acknowledges displayed results" "$(focused):$(tm capture-pane -p -t "$wl" | grep -c -e 'new answer' -e 'failed · not seen')" codex:0
CHECK
tm kill-session -t client 2>/dev/null; tm kill-session -t "$ws"

# Agent names come from share/agents.tsv by exact line: normal / boundary / bad names (running agents counted in the bar)
vd="$T/valid"; mkdir -p "$vd"
bar_working() { barp "$vd" 200 | grep -o '[0-9]* working' | head -1; }
printf 'codex=a\nagy=a\nqwen=a\nw1=a\nw2=a\nw3=a\nw4=a\n' > "$vd/team.env"
for a in codex agy qwen w1 w2 w3 w4; do echo running > "$vd/$a.status"; done
check "All seven normal agent names are accepted" "$(bar_working)" "7 working"
printf 'w4=a\nw5=a\n' > "$vd/team.env"; echo running > "$vd/w5.status"
check "Agent range accepts w4 and rejects w5" "$(bar_working)" "1 working"
printf 'xcodex=a\ncodexx=a\nw0=a\nw10=a\n=a\n' > "$vd/team.env"
for a in xcodex codexx w0 w10; do echo running > "$vd/$a.status"; done
check "Invalid agent names are ignored without crashing" "$(barp "$vd" 200 >/dev/null 2>&1; echo $?):$(bar_working)" "0:0 working"

# A copied pane uses its own registry: adding/removing names must change acceptance.
mkdir -p "$T/registry/bin" "$T/registry/share"
cp "$REPO/bin/ai-pane" "$T/registry/bin/"
cp "$REPO/share/theme.sh" "$REPO/share/config.sh" "$T/registry/share/"
cp -r "$REPO/share/themes" "$T/registry/share/"
sed '/^qwen$/d' "$REPO/share/agents.tsv" > "$T/registry/share/agents.tsv"
printf 'zeta\n' >> "$T/registry/share/agents.tsv"
printf 'running\n' > "$vd/zeta.status"
for registry_agent in zeta qwen; do
  printf '%s=a\n' "$registry_agent" > "$vd/team.env"
  expected=0; [ "$registry_agent" != zeta ] || expected=1
  check "Modified registry: $registry_agent" "$("$T/registry/bin/ai-pane" --bar "$vd" 200 | grep -o '[0-9]* working' | head -1)" "$expected working"
done
printf 'codex.*\nw[1-4]\na|b\n' > "$T/registry/share/agents.tsv"
printf 'codexZZZ=a\nw2=a\na=a\n' > "$vd/team.env"
for a in codexZZZ w2 a; do printf 'running\n' > "$vd/$a.status"; done
check "Registry metacharacters are treated literally" "$("$T/registry/bin/ai-pane" --bar "$vd" 200 | grep -o '[0-9]* working' | head -1)" "0 working"
printf 'zeta' > "$T/registry/share/agents.tsv"
printf 'zeta=a\n' > "$vd/team.env"
check "Registry accepts its final line without a newline" "$("$T/registry/bin/ai-pane" --bar "$vd" 200 | grep -o '[0-9]* working' | head -1)" "1 working"

check "Paths containing \$(...) do not execute commands" "$([ -e "$P/PWNED" ] || [ -e "$T/PWNED" ] && echo yes || echo no)" no
# 0.39.0: render every lifecycle phase with stub data at both requested widths.
phase_run="$T/visible-phases"; mkdir -p "$phase_run"
printf 'codex=review\n' > "$phase_run/team.env"
printf 'Visible phases regression\n' > "$phase_run/codex.prompt"
printf '1\t%s\t0\n' "$(date +%s)" > "$phase_run/codex.cur"
echo running > "$phase_run/claude.status"
phase_session="phase-test"
tm new-session -d -s "$phase_session" -x 120 -y 28 "$(printf '%q ' "$REPO/bin/ai-pane" --roster "$phase_run")"
phase_main=$(tm display -p -t "$phase_session" '#{pane_id}')
phase_team=$(tm split-window -h -p 45 -t "$phase_main" -P -F '#{pane_id}' "$(printf '%q ' "$REPO/bin/ai-pane" --roster "$phase_run")")
phase_detail=$(tm split-window -v -t "$phase_team" -P -F '#{pane_id}' "$(printf '%q ' "$REPO/bin/ai-pane" --detail "$phase_run")")
tm resize-pane -t "$phase_team" -y 4
tm set -w -t "$phase_session" @team_pin codex
for phase_width in 120 200; do
  tm resize-window -t "$phase_session" -x "$phase_width" -y 28
  expected_cols=$(( phase_width - phase_width * 55 / 100 - 1 ))
  tm resize-pane -t "$phase_team" -x "$expected_cols"
  pane_cols=$(tm display -p -t "$phase_team" '#{pane_width}')
  check "real geometry $phase_width: right width" "$pane_cols" "$expected_cols"
  for phase_name in queued reading searching analyzing editing testing answer seen; do
    rm -rf "$phase_run/jobs"; rm -f "$phase_run/codex.1.seen"
    printf 'running\n' > "$phase_run/codex.status"
    printf 'unknown output\n' > "$phase_run/codex.log"
    case "$phase_name" in
      queued) echo idle > "$phase_run/codex.status"; mkdir -p "$phase_run/jobs/codex.stub" ;;
      reading) printf 'exec\ncat README.md\n' > "$phase_run/codex.log" ;;
      searching) printf '· step 2 run_command ACTIVE rg phase bin/\n' > "$phase_run/codex.log" ;;
      editing) printf 'exec\napply_patch phases.diff\n' > "$phase_run/codex.log" ;;
      testing) printf '· step 3 run_command ACTIVE cargo test\n' > "$phase_run/codex.log" ;;
      answer|seen) echo "done" > "$phase_run/codex.status"; echo 'Answer text' > "$phase_run/codex.last.md" ;;
    esac
    printf '{"task":"1","writable":true,"time":%s,"phase":"%s","action":"stub action"}\n' "$(date +%s)" "$phase_name" > "$phase_run/codex.phases"
    [ "$phase_name" != seen ] || stat -c %.9Y "$phase_run/codex.status" > "$phase_run/codex.1.seen"
    team_phase="$phase_name"
    if [ "$pane_cols" -lt 79 ]; then
      case "$phase_name" in answer) team_phase="new answer";; seen) team_phase=answered;; esac
    fi
    wait_pane "$phase_team" "codex .*${team_phase} "
    wait_pane "$phase_detail" "● $phase_name"
    eventually <<'CHECK'
check "visible $phase_width: TEAM $phase_name" "$(tm capture-pane -p -t "$phase_team" | grep -c "codex .*${team_phase} ")" 1
CHECK
    eventually <<'CHECK'
check "visible $phase_width: DETAIL $phase_name" "$(tm capture-pane -p -t "$phase_detail" | grep -c "● $phase_name")" 1
CHECK
  done
  expected_header=0; [ "$pane_cols" -lt 79 ] || expected_header=1
  eventually <<'CHECK'
check "visible $phase_width: PHASE header" "$(tm capture-pane -p -t "$phase_team" | grep -c 'STATE .*PHASE .*TASK')" "$expected_header"
CHECK
  eventually <<'CHECK'
check "visible $phase_width: no raw-log binding" "$(tm capture-pane -p -t "$phase_detail" | grep -c 'raw log')" 0
CHECK
  # Real right-column geometry: newest log, final answer, queued after old task.
  for snapshot in running "done" stalled failed queued; do
    rm -rf "$phase_run/jobs"
    echo "$snapshot" > "$phase_run/codex.status"
    printf 'Visible phases regression\n' > "$phase_run/codex.prompt"
    seq -f 'log line %02g' 20 > "$phase_run/codex.log"
    printf 'exec\ncat old-file\n' >> "$phase_run/codex.log"
    echo 'Final answer visible' > "$phase_run/codex.last.md"
    printf '{"task":"1","writable":true,"time":%s,"phase":"editing","action":"OLD_ACTION"}\n' "$(date +%s)" > "$phase_run/codex.phases"
    if [ "$snapshot" = queued ]; then
      echo idle > "$phase_run/codex.status"; mkdir -p "$phase_run/jobs/codex.old"
    fi
    case "$snapshot" in
      running) pattern='run  OLD_ACTION' ;;
      done) pattern='Final answer visible' ;;
      stalled) pattern='! no activity' ;;
      failed) pattern='✗ failed' ;;
      queued) pattern='queued · starts when agent is free' ;;
    esac
    forbidden=""
    [ "$snapshot" != queued ] || forbidden='OLD_ACTION|Visible phases regression|[0-9]+ tool'
    wait_pane "$phase_detail" "$pattern" "$forbidden"
    capture=$(tm capture-pane -p -t "$phase_detail")
    case "$snapshot" in
      running|done|stalled|failed)
        state_row=$(printf '%s' "$capture" | grep -n -e '● working' -e '✓ answered' -e '! no activity' -e '✗ failed' | head -1 | cut -d: -f1)
        phase_row=$(printf '%s' "$capture" | grep -n 'queued' | head -1 | cut -d: -f1)
        check "real $phase_width: status above phases ($snapshot)" "$(( ${state_row:-999} < ${phase_row:-0} ))" 1 ;;
    esac
    case "$snapshot" in
      running) check "real $phase_width: readable action replaces raw log" "$(printf '%s' "$capture" | grep -c 'run  OLD_ACTION'):$(printf '%s' "$capture" | grep -c 'log line 20')" 1:0 ;;
      done) check "real $phase_width: final without tail" "$(printf '%s' "$capture" | grep -c 'Final answer visible'):$(printf '%s' "$capture" | grep -c 'tail of')" 1:0 ;;
      queued) check "real $phase_width: no old actions/prompt/tools" "$(printf '%s' "$capture" | grep -cE 'OLD_ACTION|Visible phases regression|[0-9]+ tool')" 0 ;;
      stalled|failed)
        tail_row=$(printf '%s' "$capture" | grep -n 'NOW' | head -1 | cut -d: -f1)
        check "real $phase_width: status above actions ($snapshot)" "$(( ${state_row:-999} < ${tail_row:-0} ))" 1 ;;
    esac
    check "real $phase_width: no invented verdicts" "$(printf '%s' "$capture" | grep -c '✓0 ~0 ✗0')" 0
    if [ -n "${PHASE_CAPTURE_DIR:-}" ]; then
      mkdir -p "$PHASE_CAPTURE_DIR"
      tm capture-pane -p -t "$phase_team" > "$PHASE_CAPTURE_DIR/$phase_width-$snapshot-team.txt"
      printf '%s\n' "$capture" > "$PHASE_CAPTURE_DIR/$phase_width-$snapshot-detail.txt"
    fi
  done
done
tm kill-session -t "$phase_session"

# Saved paths abbreviate only a complete HOME directory prefix.
python3 - "$REPO" <<'PYCRASH'
import os, pathlib, subprocess, sys, tempfile
repo = pathlib.Path(sys.argv[1])
with tempfile.TemporaryDirectory() as directory:
    root = pathlib.Path(directory)
    home = root / 'home'
    mock = root / 'bin'; mock.mkdir()
    (mock / 'tmux').write_text('#!/bin/sh\necho 80\n')
    (mock / 'tmux').chmod(0o755)
    for run, expected in ((home / 'run', '~/run'),
                          (root / 'homesuffix/run', str(root / 'homesuffix/run'))):
        run.mkdir(parents=True)
        result = subprocess.run(['bash', repo / 'share/crash-screen.sh', run, '3'],
            input='\n', capture_output=True, text=True,
            env=dict(os.environ, HOME=str(home), PATH=str(mock)+':'+os.environ['PATH'],
                     TMUX_PANE='%1', NO_COLOR='1'))
        assert result.returncode == 0, result
        assert 'Run saved:\n' + expected + '\n' in result.stdout, result.stdout
print('crash saved path: HOME boundary cases passed')
PYCRASH
[ "$?" -eq 0 ] || fail=$((fail+1))

echo; echo "  $pass ok, $fail failed"
[ "$fail" -eq 0 ]
