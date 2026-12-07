# shellcheck shell=bash
# Shared agent registry. Historical statistics always use the full registry.
ai_agents() {
  local count="${AI_CLAUDE_WORKERS:-0}" a
  [[ "$count" =~ ^[0-4]$ ]] || { echo 'AI_CLAUDE_WORKERS: expected 0..4; using 0 Claude workers' >&2; count=0; }
  AGENTS=()
  while IFS= read -r a || [ -n "$a" ]; do
    [[ "$a" != w* ]] || [ "${a#w}" -le "$count" ] || continue
    AGENTS+=("$a")
  done < "$(dirname "${BASH_SOURCE[0]}")/agents.tsv"
}
ai_agent_valid() {
  local a
  for a in "${AGENTS[@]}"; do [ "$a" != "$1" ] || return 0; done
  return 1
}
ai_agents
