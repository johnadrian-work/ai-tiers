#!/bin/bash
# Regression tests for the launcher itself (bin/ai, install.sh, aix config).
# Stubs only — no agent is launched, no network, no real ~/.config/aider/.env (HOME is a temp dir).
# Run: tests/test-ai.sh   (each case = a finding of the 2026-11-01 team run, CHANGELOG 0.21.3)

set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)" && [ -d "$T" ] || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/proj"

# agents: print what they got and where they run; exit code chosen by the caller
for a in claude agy codex opencode qwen gemini; do
  printf '#!/bin/bash\necho "%s-STUB $* PWD=$PWD"\necho "SESSION_ID_EXPORTED=$(env | grep -c ^SESSION_ID=) KEY_EXPORTED=$(env | grep -c ^OPENROUTER_API_KEY=)"\necho "NO_COLOR_STATE=${NO_COLOR-unset}"\nsleep "${STUB_SLEEP:-0}"\nexit "${STUB_RC:-0}"\n' "${a^^}" > "$T/bin/$a"
  chmod +x "$T/bin/$a"
done
# curl: the OpenRouter credits probe (and the local ones, which only need "some JSON")
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
case "${CURL_MODE:-ok}" in
  ok)      printf '{"data":{"total_credits":10,"total_usage":2.5}}' ;;
  badjson) printf '{}' ;;
  fail)    exit 7 ;;
esac
EOF
chmod +x "$T/bin/curl"
# fzf: consumes the list, prints what FZF_PICK says (empty + rc 130 = Esc)
cat > "$T/bin/fzf" <<'EOF'
#!/bin/bash
cat >/dev/null
printf "%s\n" "ai-tiers · project > " >&2
[ -n "${FZF_PICK:-}" ] || exit 130
printf '%s\n' "$FZF_PICK"
EOF
chmod +x "$T/bin/fzf"
printf '#!/bin/bash\necho TSWITCH-STUB\n' > "$T/bin/tswitch"; chmod +x "$T/bin/tswitch"

export PATH="$T/bin:$PATH" HOME="$T/home" AI_TIERS_PROJECTS_ROOT="$T/root"
export AI_ENV_FILE="$HOME/.config/aider/.env"
export QWEN_LOCAL_URL=http://localhost:8080/v1
AI="$REPO/bin/ai"
strip() { sed 's/\x1b\[[0-9;]*m//g'; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL  %s — %s\n' "$1" "$2"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }
has()   { if grep -q -- "$3" <<<"$2"; then ok "$1"; else bad "$1" "missing '$3' in: $(head -c 300 <<<"$2")"; fi; }
hasnt() { if grep -q -- "$3" <<<"$2"; then bad "$1" "unexpected '$3'"; else ok "$1"; fi; }

echo "dispatch"
out=$("$AI" foo 2>"$T/err" </dev/null); rc=$?
check "ai foo → rc 2" "$rc" 2
has   "ai foo reports an error on stderr" "$(cat "$T/err")" "unknown argument 'foo'"
check "ai foo does not draw the menu" "$out" ""
"$AI" kimi </dev/null >/dev/null 2>&1; check "Removed tier ai kimi returns rc 2" "$?" 2
out=$("$AI" --help); check "ai --help → rc 0" "$?" 0
hasnt "ai --help omits the row 'kimi  T6'" "$out" "^  kimi "
check "ai version = VERSION" "$("$AI" version)" "ai-tiers $(cat "$REPO/VERSION")"
out=$(STUB_RC=42 "$AI" claude --x 2>/dev/null); rc=$?
has   "ai claude --x passes arguments to the agent" "$out" "CLAUDE-STUB --x"
check "ai claude preserves agent exit code 42" "$rc" 42
out=$("$AI" status); has "ai status → tswitch" "$out" "TSWITCH-STUB"

echo "menu"
# stdin: mode line, choice line, ... ; rc of `ai` lands in $T/rc ($(...) hides PIPESTATUS)
menu() { printf '%b' "$1" | "$AI" > "$T/out" 2>&1; echo $? > "$T/rc"; strip < "$T/out"; }
out=$(menu '\n\n'); check "Empty menu input returns rc 0" "$(cat "$T/rc")" 0
version=$(cat "$REPO/VERSION")
check "Solo banner displays the version once" "$(grep -Fc "v$version" <<<"$out")" 1
check "Banner precedes the project prompt" "$(awk -v v="v$version" 'index($0,v) {b=NR} /ai-tiers · project > / {p=NR} END {print (b > 0 && p > b)}' <<<"$out")" 1
# Inspect raw output because menu() strips ANSI for the other assertions.
NO_COLOR='' AI_THEME=poarta menu '\n\n' >/dev/null
has "Legacy poarta skin colors the menu" "$(cat "$T/out")" $'\033\[38;2;'
for value in '' preserved; do
  NO_COLOR="$value" AI_THEME=poarta menu '\nc\n' >/dev/null
  has "Menu preserves child NO_COLOR='$value'" "$(cat "$T/out")" "NO_COLOR_STATE=$value$"
done
env -u NO_COLOR AI_THEME=poarta "$AI" claude >"$T/child.out"
has "Launcher preserves unset child NO_COLOR" "$(cat "$T/child.out")" 'NO_COLOR_STATE=unset$'
# Same launcher, isolated team stub: no real tmux or agents launched.
mkdir -p "$T/team/bin"
cp "$AI" "$T/team/bin/ai"; cp "$REPO/VERSION" "$T/team/VERSION"
# The launcher uses the shared configuration loader beside bin/.
mkdir -p "$T/team/share"
cp "$REPO/share/config.sh" "$REPO/share/config.py" "$REPO/share/theme.sh" "$T/team/share/"
cp -r "$REPO/share/themes" "$T/team/share/"
# Help and version must survive unknown or unavailable themes without diagnostics.
for flag in --help --version; do
  AI_THEME=does-not-exist "$T/team/bin/ai" "$flag" >"$T/theme.out" 2>"$T/theme.err"
  check "Unknown theme keeps $flag available" "$?" 0
  check "Unknown theme keeps $flag silent on stderr" "$(cat "$T/theme.err")" ""
done
mv "$T/team/share/theme.sh" "$T/team/share/theme.saved"
for flag in --help --version; do
  "$T/team/bin/ai" "$flag" >"$T/theme.out" 2>"$T/theme.err"
  check "Missing theme keeps $flag available" "$?" 0
  check "Missing theme keeps $flag silent on stderr" "$(cat "$T/theme.err")" ""
done
mv "$T/team/share/theme.saved" "$T/team/share/theme.sh"

mv "$T/team/share/themes" "$T/team/share/themes.saved"
"$T/team/bin/ai" --version >"$T/theme.out" 2>"$T/theme.err"
check "Missing skins keep --version available" "$?" 0
check "Missing skins keep --version silent on stderr" "$(cat "$T/theme.err")" ""
check "Missing skins preserve version output" "$(cat "$T/theme.out")" "ai-tiers $version"
printf '\n\n' | "$T/team/bin/ai" >"$T/theme.out" 2>"$T/theme.err"
hasnt "Missing skins avoid palette arithmetic errors" "$(cat "$T/theme.err")" 'invalid integer constant'
hasnt "Missing skins render without color" "$(cat "$T/theme.out")" $'\033\['
mv "$T/team/share/themes.saved" "$T/team/share/themes"
cp "$T/team/share/themes/emerald.sh" "$T/team/share/themes/custom.sh"
printf '\n\n' | NO_COLOR='' AI_THEME=custom "$T/team/bin/ai" >"$T/theme.out" 2>"$T/theme.err"
has "Custom skin colors the menu" "$(cat "$T/theme.out")" $'\033\[38;2;'

printf '#!/bin/bash\necho TEAM-STUB\n' > "$T/team/bin/ai-team"
chmod +x "$T/team/bin/ai-team"
team_out=$(printf 'e\n' | "$T/team/bin/ai" 2>&1 | strip)
check "Team banner receives the version once" "$(grep -Fc "v$version" <<<"$team_out")" 1
check "banner: team after banner and picker" "$(awk -v v="v$version" 'index($0,v) {b=NR} /ai-tiers · project > / {p=NR} /TEAM-STUB/ {t=NR} END {print (b > 0 && p > b && t > p)}' <<<"$team_out")" 1
for mode in t T e E; do
  mode_out=$(printf '%s\n' "$mode" | "$T/team/bin/ai" 2>&1 | strip)
  has "picker: $mode selects team mode" "$mode_out" "TEAM-STUB"
done

printf '#!/bin/bash\nexit 0\n' > "$T/bin/npx"; chmod +x "$T/bin/npx"
for direct in stats tokens status claude; do
  direct_out=$("$AI" "$direct" </dev/null 2>&1)
  hasnt "banner: ai $direct stays without a logo" "$direct_out" '█▀▀'
done
has "menu: Claude shows installed" "$out" "claude .*installed"
hasnt "menu omits row [T6]" "$out" "\[T6\]"
has   "menu: T3 balance from valid JSON (\$7.50)" "$out" "deepseek .*\$7.50"
out=$(CURL_MODE=badjson menu '\n\n'); has "menu: unexpected JSON shows T3 DOWN" "$out" "deepseek .*DOWN"
out=$(CURL_MODE=fail menu '\n\n');    has "menu: curl failure shows T3 DOWN" "$out" "deepseek .*DOWN"
out=$(menu '\nc\\\nx\n')
has   "menu: read -r preserves backslashes instead of selecting codex" "$out" "Invalid choice"
hasnt "menu: read -r does not start codex" "$out" "CODEX-STUB"
check "Invalid menu choices return rc 1" "$(cat "$T/rc")" 1
out=$(menu '\nc\n'); has "menu: c starts claude in the current directory" "$out" "CLAUDE-STUB  PWD=$PWD"

echo "picker"
out=$(FZF_PICK=$'gone\t/nonexistent/x' menu '')
check "Inaccessible project directories return rc 1 without a menu" "$(cat "$T/rc")" 1
has   "picker: inaccessible directory reports an error" "$out" "inaccessible project: /nonexistent/x"
hasnt "picker: inaccessible directory skips the team prompt" "$out" "team"
out=$(FZF_PICK=$'proj\t'"$T/proj" menu '\nc\n')
has   "picker: selected project becomes the agent directory" "$out" "PWD=$T/proj"
out=$(menu '\nc\n'); has "picker: Esc keeps the current directory" "$out" "PWD=$PWD"

echo ".env"
mkdir -p "$HOME/.config/aider"; printf 'OPENROUTER_API_KEY=stub-key\nfalse\n' > "$HOME/.config/aider/.env"
out=$("$AI" claude 2>/dev/null)
has "set -a closes even when the last .env command fails (SESSION_ID stays private)" "$out" "SESSION_ID_EXPORTED=0"
has ".env is exported to the agent (OPENROUTER_API_KEY)" "$out" "KEY_EXPORTED=1"
rm -f "$HOME/.config/aider/.env"

echo "aix and tswitch session (0.25.4)"
# `ai` calls ~/.local/bin/aix: a stub that records its arguments
mkdir -p "$HOME/.local/bin"; printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> %q\n' "$T/aix.calls" > "$HOME/.local/bin/aix"
chmod +x "$HOME/.local/bin/aix"
STUB_SLEEP=2 STUB_RC=7 "$AI" claude </dev/null >/dev/null 2>&1 & p=$!; sleep 1; kill -TERM $p; wait $p; rc=$?
check "TERM closes the ai session once and preserves the agent exit code" "$rc:$(grep -c '^session end ' "$T/aix.calls")" "7:1"
check "Missing terminal reports unknown --tty on one line" "$(grep -c -- '--tty unknown --pid ' "$T/aix.calls")" 1
rm -f "$HOME/.local/bin/aix"
out=$(CURL_MODE=badjson "$REPO/bin/tswitch")
has "tswitch: unexpected JSON shows T3 DOWN" "$out" "T3 OpenRouter:  DOWN"
has "tswitch: unexpected JSON shows T4 DOWN without 'OK ( models loaded)'" "$out" "T4 Ollama:      DOWN"

echo "install.sh"
H2="$T/home2"; mkdir -p "$H2/.local/bin"
ln -s "$REPO/bin/does-not-exist" "$H2/.local/bin/old"      # dangling link into this repo → removed
ln -s /usr/bin/true "$H2/.local/bin/other"                   # foreign link → untouched
printf 'old' > "$H2/.local/bin/tswitch"                    # a regular file of the same name → moved aside, not lost
out=$(HOME="$H2" "$REPO/install.sh" 2>&1); check "install.sh → rc 0" "$?" 0
check "Installer backs up existing files before linking" "$(cat "$H2"/.local/bin/tswitch.pre-ai-tiers.* 2>/dev/null):$(readlink "$H2/.local/bin/tswitch")" "old:$REPO/bin/tswitch"
check "Installer links ai" "$(readlink "$H2/.local/bin/ai")" "$REPO/bin/ai"
check "Installer does not link __pycache__" "$([ -e "$H2/.local/bin/__pycache__" ] && echo yes || echo no)" no
check "Installer removes broken repository links" "$([ -L "$H2/.local/bin/old" ] && echo yes || echo no)" no
check "Installer preserves foreign links" "$([ -L "$H2/.local/bin/other" ] && echo yes || echo no)" yes
check "Removed gemini-wrapper.sh stays absent" "$([ -e "$REPO/bin/gemini-wrapper.sh" ] && echo yes || echo no)" no

# Restrict PATH to installer prerequisites, deliberately omitting tmux and flock.
mkdir -p "$T/install-bin"
for tool in bash dirname mkdir basename readlink ln cat python3 git curl; do
  ln -s "$(command -v "$tool")" "$T/install-bin/$tool"
done
out=$(HOME="$T/missing-home" PATH="$T/install-bin" /bin/bash "$REPO/install.sh" 2>&1)
check "Installer succeeds without tmux and flock" "$?" 0
has "Installer names missing prerequisites" "$out" "Missing system prerequisites: tmux flock"
has "Installer gives prerequisite package command" "$out" "sudo apt install -y bash tmux python3 git util-linux curl ca-certificates"
has "Installer still prints next steps" "$out" "Next steps:"
has "Installer next steps include doctor" "$out" "Run ai doctor"

echo "aix config (static)"

check "aix does not put the memory key in URLs or network errors" "$(grep -c 'api_key=' "$REPO"/tools/aix/src/*.rs | awk -F: '{s+=$2} END{print s}')" 0

echo; echo "  $pass ok, $fail failed"
[ "$fail" -eq 0 ]
