# shellcheck shell=bash
# Shared assertions for the private tmux test servers.
check() { if [ "${polling:-0}" = 1 ]; then check_label=$1; check_actual=$2; check_expected=$3; [ "$2" = "$3" ]; return; fi; if [ "$2" = "$3" ]; then pass=$((pass+1)); printf '  ok    %s\n' "$1"
          else fail=$((fail+1)); printf '  FAIL  %s — expected %q, got %q\n' "$1" "$3" "$2"; fi; }
# Re-evaluate the assertion, including command substitutions, after each renderer tick.
# Only literal test code is passed here; fixture values are expanded by eval once.
eventually() {
  local assertion deadline=$((SECONDS + ${1:-10})) diagnostic_pane
  assertion=$(cat)
  while :; do
    polling=1
    eval "$assertion" && { polling=0; check "$check_label" "$check_actual" "$check_expected"; return; }
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.1
  done
  polling=0
  printf '  Timed out after %ss waiting for rendered state:\n' "${1:-10}"
  check "$check_label" "$check_actual" "$check_expected"
  while read -r diagnostic_pane; do
    printf '\n--- captured pane %s ---\n' "$diagnostic_pane"
    tm capture-pane -p -t "$diagnostic_pane"
  done < <(tm list-panes -a -F '#{pane_id}')
  exit 1
}
