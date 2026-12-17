#!/bin/bash
# Preset matrix for ai-team: drives the real script in a private tmux server with a
# stub claude + stub agy, then reads the panes back. No network, no cost.
# Captures each real pane in all presets. Run: tests/test-presets.sh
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
mkdir -p "$T/home/.codex"
echo '{}' > "$T/home/.codex/auth.json"
for fixture in codex qwen; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$fixture"; chmod +x "$T/bin/$fixture"; done
printf '#!/bin/sh\nexit 0\n' > "$T/bin/curl"
chmod +x "$T/bin/curl"
# claude stub: runs until the test says quit, then exits 3 (a crash must not take the panes down)
printf '#!/bin/bash\nprintf \"Claude fixture: orchestrator ready\\n\"\nwhile [ ! -e %q ]; do sleep 0.2; done\nexit 3\n' "$T/claude.quit" > "$T/bin/claude"
# agy answers in stream-json (what ai-task asks for since 0.23.0): init + result
printf '#!/bin/bash\nprintf '"'"'%%s\\n'"'"' '"'"'{"event":"init","conversation_id":"570b24ea-f749-4425-95dd-324af9a6ca7f","init":{}}'"'"' '"'"'{"event":"result","result":{"status":"SUCCESS","response":"ok\\n"}}'"'"'\n' > "$T/bin/agy"
# aix stub: records its arguments (the conclusion must reach memory through `aix remember`)
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > %q\n' "$T/aix.args" > "$T/bin/aix"
chmod +x "$T/bin/claude" "$T/bin/agy" "$T/bin/aix"
pass=0; fail=0
tm() { tmux -L "$SOCK" "$@"; }
# shellcheck source=tests/lib/tmux-poll.sh
. "$REPO/tests/lib/tmux-poll.sh"
# the bar as plain text: ai-pane --bar writes tmux styles (#[fg=…]) for the status line
barp() { "$REPO/bin/ai-pane" --bar "$@" | sed 's/#\[[^]]*\]//g'; }
chars() { printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | wc -c; }
# ~330 chars: 4+ rows in the right column — 0.20.0 sized it to 4 and the trailing newline
# Poll observable state with a deadline; no startup timing assumptions.
await() {
  local end=$((SECONDS+20))
  until "$@"; do
    if [ "$SECONDS" -ge "$end" ]; then
      printf 'Timed out waiting for %s; captured panes:\n' "$*" >&2
      local id
      while read -r id; do
        printf '\n--- captured pane %s ---\n' "$id" >&2
        tm capture-pane -p -t "$id" >&2
      done < <(tm list-panes -a -F '#{pane_id}')
      exit 1
    fi
    sleep 0.05
  done
}
contains() { tm capture-pane -p -t "$1" | grep -q "$2"; }
started() { sess=$(tm list-sessions -F '#{session_name}' | grep '^ai-pr-' | head -1); [ -n "$sess" ]; }
pane() { tm list-panes -t "$sess" -F '#{pane_id} #{@label}' | awk -v label="$1" '$2==label{print $1}'; }
height() { tm display -p -t "$(pane "$1")" '#{pane_height}'; }
layout() { tm display -p -t "$sess" '#{window_layout}'; }
geometry_valid() {
  tm list-panes -t "$sess" -F '#{@label}|#{pane_left}|#{pane_top}|#{pane_width}|#{pane_height}' |
    python3 -c 'import sys,itertools
preset=sys.argv[1]; width,height=map(int,sys.argv[2:])
panes={}
for line in sys.stdin:
    label,*rect=line.strip().split("|"); panes[label.split(" ·")[0]]=tuple(map(int,rect))
assert set(panes)=={"BRIEF","PLAN","CLAUDE","TEAM","DETAIL"},panes
for x,y,w,h in panes.values():
    assert min(x,y)>=0 and min(w,h)>0 and x+w<=width and y+h<=height,panes
for (x,y,w,h),(a,b,c,d) in itertools.combinations(panes.values(),2):
    assert x+w<=a or a+c<=x or y+h<=b or b+d<=y,panes
main,team,detail,plan,brief=(panes[k] for k in ("CLAUDE","TEAM","DETAIL","PLAN","BRIEF"))
assert main[0]==0 and team[0]==detail[0]>main[2] and detail[1]>team[1],panes
if preset=="classic":
    assert team[0]==plan[0]==brief[0] and team[1]<detail[1]<plan[1]<brief[1],panes
else:
    assert brief[0]==plan[0]==0 and brief[2]==plan[2]==width,panes
    assert brief[1]<plan[1]<main[1]==team[1],panes

print("valid")' "$preset" "$width" "$(tm display -pt "$sess" '#{window_height}')"
}
CAP="$T/captures.txt"
[ "${UPDATE_CAPTURES:-0}" != 1 ] || CAP="${CAPTURES_PATH:?Set CAPTURES_PATH to the capture output path}"
: > "$CAP"
# A user binding must survive the guarded team override.
tm new-session -d -s bindings "$T/sleep-bin/sleep 600"
tm bind-key b last-window
tm bind-key t 'display-message native-t ; clock-mode'
brief=$(python3 -c 'print("START "+"word "*57+"END123456",end="")')
for preset in plan-top classic focus; do
  for dim in 120x30 160x45 200x55 120x40; do
    width=${dim%x*}; rows=${dim#*x}
    tm new-session -d -s launch -x "$width" -y "$rows" -c "$T" \
      "env -i QWEN_LOCAL_URL=http://localhost:8080/v1 AI_LAYOUT=$preset AI_CLAUDE_WORKERS=0 HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" ai-team $(printf %q "$P"); $T/sleep-bin/sleep 30"
    await contains launch 'workers:' || :
    tm send-keys -t launch Enter
    await contains launch 'roles:' || :
    tm send-keys -t launch Enter
    await contains launch 'Worker mode:' || :
    tm send-keys -t launch Enter
    await contains launch 'what to do today' || :
    tm send-keys -t launch -l "$brief"; tm send-keys -t launch Enter
    sess=''; await started || { tm capture-pane -p -t launch; exit 1; }
    await contains launch "✓ run" || :
    bp=$(pane BRIEF); pp=$(pane PLAN); dp=$(pane DETAIL)
    run=$(find "$T/home/.ai-runs" -name layout.sh -printf '%T@ %h\n' | sort -nr | head -1 | cut -d' ' -f2-)
    if [ "$preset" = focus ]; then
      eventually <<'CHECK'
      check "$preset $dim CLAUDE fills window" "$(tm display -p -t "$(pane CLAUDE)" '#{pane_width}:#{window_zoomed_flag}')" "$width:1"
CHECK
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
    fi
    ready() { [ "$(height BRIEF)" = "$expected" ] && contains "$bp" START; }
    expected=1; [ "$preset" = classic ] || [ "$rows" -lt 35 ] || expected=3
    await ready || :
    eventually <<'CHECK'
    check "$preset $dim brief height" "$(height BRIEF)" "$expected"
CHECK
    eventually <<'CHECK'
    check "$preset $dim nonoverlapping preset geometry" "$(geometry_valid)" valid
CHECK
    eventually <<'CHECK'
    check "$preset $dim five panes" "$(tm list-panes -t "$sess" | wc -l)" 5
CHECK
    eventually <<'CHECK'
    check "$preset $dim persisted" "$(grep '^AI_LAYOUT=' "$run/team.env")" "AI_LAYOUT=$preset"
CHECK
    if [ "$preset" != classic ]; then
      eventually <<'CHECK'
      check "$preset $dim brief full width" "$(tm display -p -t "$bp" '#{pane_width}')" "$width"
CHECK
      if [ "$rows" -ge 35 ]; then
        await contains "$bp" END123456
        eventually <<'CHECK'
        check "$preset $dim 300 chars visible" "$(contains "$bp" END123456 && echo yes)" yes
CHECK
      fi
    fi
    printf -- '- [x] explore\n- [x] implement\n- [~] verify layout\n- [ ] conclude\n' > "$run/plan.md"
    await contains "$pp" 'verify layout' || :
    if [ "$preset" != classic ]; then
      eventually <<'CHECK'
      check "$preset $dim plan below brief" "$(tm display -p -t "$pp" '#{pane_top}')" "$((expected+2))"
CHECK
      if [ "$rows" -lt 35 ]; then
        eventually <<'CHECK'
        check "$preset $dim short plan" "$(height PLAN)" 3
CHECK
      fi
      eventually <<'CHECK'
      check "$preset $dim current marker" "$(contains "$pp" '← now' && echo yes)" yes
CHECK
    fi
    if [ "$preset" != classic ]; then
      printf -- '- [~] 界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界界\n- [ ] NEXTSTEP\n' > "$run/plan.md"
      if [ "$(height PLAN)" -le 2 ]; then await contains "$pp" '~2 left' || :; else await contains "$pp" NEXTSTEP || :; fi
      eventually <<'CHECK'
      check "$preset $dim plan shows pending progress without CJK wrap" "$( { contains "$pp" NEXTSTEP || contains "$pp" '~2 left'; } && contains "$pp" '← now' && echo yes)" yes
CHECK
    fi
    eventually <<'CHECK'
    check "$preset $dim guarded popup binding" "$(tm list-keys -T prefix b | grep -c 'if-shell.*@team_brief.*last-window')" 1
CHECK
    eventually <<'CHECK'
    check "$preset $dim popup pager" "$(grep -c 'env -u LESS less -R' "$run/brief-popup.sh")" 1
CHECK
    eventually <<'CHECK'
    check "$preset $dim guarded focus binding" "$(tm list-keys -T prefix t | grep -c 'if-shell.*@team_toggle.*native-t.*clock-mode')" 1
CHECK
    base_team=$(height TEAM)
    echo waiting > "$run/claude.status"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    eventually <<'CHECK'
    check "$preset $dim ACT NOW height budget" "$(height TEAM)" "$((base_team+2))"
CHECK
    echo running > "$run/claude.status"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    before=$(layout)
    if [ "$preset" != focus ]; then
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
      echo waiting > "$run/claude.status"
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
      await contains "$(pane TEAM)" agy || :
      eventually <<'CHECK'
      check "$preset $dim focused CLAUDE fills width" "$(tm display -p -t "$(pane CLAUDE)" '#{pane_width}:#{window_zoomed_flag}')" "$width:1"
CHECK
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
      all_agents() { contains "$(pane TEAM)" agy && contains "$(pane TEAM)" codex && contains "$(pane TEAM)" qwen; }
      await all_agents || :
      eventually <<'CHECK'
      check "$preset $dim focus exit recalculates ACT NOW" "$(height TEAM)" "$((base_team+2))"
CHECK
      eventually <<'CHECK'
      check "$preset $dim focus exit shows agents" "$(all_agents && echo yes)" yes
CHECK
      echo running > "$run/claude.status"
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    fi
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
    eventually <<'CHECK'
    check "$preset $dim toggle twice restores geometry" "$(layout)" "$before"
CHECK
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
    tm resize-window -t "$sess" -y "$((rows+5))"
    pending_ready() { [ -f "$run/layout.pending" ]; }
    await pending_ready
    check "$preset $dim focused resize preserves zoom" "$(tm display -pt "$sess" '#{window_zoomed_flag}')" 1
    tm resize-pane -Z -t "$(pane CLAUDE)"
    reflowed() { [ ! -f "$run/layout.pending" ] && [ "$(height PLAN)" = 4 ] && [ "$(height TEAM)" = "$base_team" ]; }
    await reflowed
    check "$preset $dim native unzoom reflows panes" "$(height PLAN):$(height TEAM)" "4:$base_team"
    tm resize-window -t "$sess" -y "$rows"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    check "$preset $dim native unzoom clears focus" "$(tm show -wqv -t "$sess" @team_layout_focus):$(tm display -pt "$sess" '#{window_zoomed_flag}')" 0:0
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
    check "$preset $dim one toggle refocuses" "$(tm display -pt "$(pane CLAUDE)" '#{window_zoomed_flag}:#{pane_active}')" 1:1
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
    tm resize-window -t "$sess" -y 9
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    check "$preset $dim nine-row layout succeeds" "$?" 0
    tm resize-window -t "$sess" -y "$rows"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    # Finish any in-flight layout before setting zoom; queued layouts must observe it.
    exec 9> "$run/layout.lock"
    flock 9
    tm resize-pane -Z -t "$dp"
    tm set -w -t "$sess" @team_layout_focus 1
    tm resize-window -t "$sess" -x "$((width-1))" -y "$rows"
    flock -u 9
    exec 9>&-
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh" || :
    eventually <<'CHECK'
    check "$preset $dim resize preserves zoom" "$(tm display -p -t "$dp" '#{window_zoomed_flag}')" 1
CHECK
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/focus.sh"
    check "$preset $dim toggle preserves other pane zoom" "$(tm display -pt "$dp" '#{window_zoomed_flag}:#{pane_active}')" 1:1
    tm resize-pane -Z -t "$dp"
    tm resize-window -t "$sess" -x "$width" -y "$rows"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    await ready || :
    roster_ready() {
      contains "$(pane TEAM)" agy && ! contains "$(pane TEAM)" 'ACT NOW'
    }
    await roster_ready || :
    await contains "$dp" '○ idle' || :
    eventually <<'CHECK'
    check "$preset $dim detail rendered after resize" "$(contains "$dp" '○ idle' && echo yes)" yes
CHECK
    await contains "$(pane TEAM)" agy || :
    eventually <<'CHECK'
    check "$preset $dim roster visible" "$(contains "$(pane TEAM)" agy && echo yes)" yes
CHECK
    if [ "$preset:$dim" = focus:120x30 ]; then
      echo waiting > "$run/claude.status"
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
      await contains "$(pane TEAM)" 'ACT NOW' || :
      await contains "$(pane TEAM)" agy || :
    fi
    {
      printf '\n=== %s %s ===\n' "$preset" "$dim"
      tm list-panes -t "$sess" -F '#{@label}: #{pane_width}x#{pane_height} @ #{pane_left},#{pane_top}'
      while read -r id; do
        printf '\n--- %s ---\n' "$(tm display -p -t "$id" '#{@label}')"
        tm capture-pane -p -t "$id"
      done < <(tm list-panes -t "$sess" -F '#{pane_id}')
    } >> "$CAP"
    if [ "$preset:$dim" = plan-top:160x45 ]; then
      tm new-session -d -s client -x "$width" -y "$rows" \
        "env -u TMUX tmux -L $SOCK attach-session -t $sess"
      await contains client START || :
      await contains client 'agy.*idle' || :
      await contains client 'prefix y pin' || :
      eventually <<'CHECK'
      check "real client status bar rendered" "$(contains client 'prefix y pin' && echo yes)" yes
CHECK
      printf '\n=== plan-top 160x45 whole window (real tmux client) ===\n' >> "$CAP"
      tm capture-pane -pt client >> "$CAP"
      prefix=$(tm show -gv prefix)
      tm send-keys -t client "$prefix" b
      await contains client '# Brief' || :
      eventually <<'CHECK'
      check "prefix b opens full brief in real client" "$(contains client '# Brief' && echo yes)" yes
CHECK
      tm send-keys -t client q
      tm send-keys -t client "$prefix" t
      focused() { [ "$(tm display -pt "$sess" '#{window_zoomed_flag}')" = 1 ]; }
      await focused || :
      eventually <<'CHECK'
      check "prefix t focuses real client" "$(tm display -p -t "$(pane CLAUDE)" '#{pane_width}:#{window_zoomed_flag}')" "$width:1"
CHECK
      tm send-keys -t client "$prefix" t
      restored() { [ "$(layout)" = "$before" ]; }
      await restored || :
      eventually <<'CHECK'
      check "prefix t twice restores real client" "$(layout)" "$before"
CHECK
      native=$(tm new-window -d -t "$sess" -n native -P -F '#{pane_id}')
      tm select-window -t "$native"
      tm send-keys -t client "$prefix" t
      clock() { [ "$(tm display -pt "$native" '#{pane_in_mode}')" = 1 ]; }
      await clock || :
      eventually <<'CHECK'
      check "prefix t retains native clock outside team" "$(tm display -pt "$native" '#{pane_in_mode}')" 1
CHECK
      tm send-keys -t client q
      tm send-keys -t client "$prefix" b
      team_window() { [ "$(tm display -pt "$sess" '#{window_name}')" = team ]; }
      await team_window || :
      eventually <<'CHECK'
      check "prefix b retains existing last-window binding outside team" "$(tm display -pt "$sess" '#{window_name}')" team
CHECK
      tm kill-window -t "$native"
      tm kill-session -t client
    fi
    if [ "$preset:$dim" = plan-top:120x40 ]; then
      tm resize-window -t "$sess" -x 120 -y 34
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
      short_band() { [ "$(height BRIEF):$(height PLAN)" = 1:3 ]; }
      await short_band || :
      eventually <<'CHECK'
      check "height 34 selects compact band" "$(height BRIEF):$(height PLAN)" 1:3
CHECK
      tm resize-window -t "$sess" -x 120 -y 35
      TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
      tall_band() { [ "$(height BRIEF):$(height PLAN)" = 3:4 ]; }
      await tall_band || :
      eventually <<'CHECK'
      check "height 35 selects expanded band" "$(height BRIEF):$(height PLAN)" 3:4
CHECK
    fi
    # Exercise display-cell wrapping and terminal control sanitization in the live pane.
    printf '# Brief\n\nSTART 界界 e\033[31mRED\033[0m \033]0;INJECTED\007 END123456\n' > "$run/brief.md"
    tm resize-window -t "$sess" -x 80 -y "$rows"
    TMUX="$(tm display -p '#{socket_path}'),0,0" "$run/layout.sh"
    await contains "$bp" "START 界界 eRED  *END123456" || :
    eventually <<'CHECK'
    check "$preset $dim CJK and control sanitized" "$(tm capture-pane -pt "$bp" | grep -cE 'START 界界 eRED +END123456')" 1
CHECK
    eventually <<'CHECK'
    check "$preset $dim no OSC payload" "$(tm capture-pane -pt "$bp" | grep -c INJECTED)" 0
CHECK
    tm kill-session -t "$sess"; tm kill-session -t launch
  done
done
tm new-session -d -s launch -x 120 -y 40 -c "$T" \
  "env -i QWEN_LOCAL_URL=http://localhost:8080/v1 AI_LAYOUT=bogus AI_SANDBOX=0 AI_CLAUDE_WORKERS=0 HOME=$T/home PATH=$T/bin:$REPO/bin:/usr/bin:/bin TERM=tmux-256color TMUX=\"\$TMUX\" ai-team $(printf %q "$P"); $T/sleep-bin/sleep 30"
await contains launch workers: || :; tm send-keys -t launch Enter
await contains launch roles: || :; tm send-keys -t launch Enter
await contains launch 'what to do today' || :
tm send-keys -t launch -l fallback; tm send-keys -t launch Enter
await contains launch '✓ run' || :
sess=''; await started || :
run=$(find "$T/home/.ai-runs" -name layout.sh -printf '%T@ %h\n' | sort -nr | head -1 | cut -d' ' -f2-)
eventually <<'CHECK'
check "invalid layout warns" "$(contains launch 'invalid AI_LAYOUT=bogus; using classic' && echo yes)" yes
CHECK
eventually <<'CHECK'
check "invalid layout persists classic" "$(grep '^AI_LAYOUT=' "$run/team.env")" AI_LAYOUT=classic
CHECK
tm kill-session -t "$sess"; tm kill-session -t launch
printf '\n%s ok, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
