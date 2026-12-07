# shellcheck shell=bash
# Shared configuration entry point. Only validated Python output is evaluated.
ai_load_config() {
  local assignments
  assignments=$(python3 -I "$(dirname "${BASH_SOURCE[0]}")/config.py") || return 2
  eval "$assignments"
}

# Merge role files by basename. User files replace bundled files with the same name.
ai_role_files() {
  local f name dir root resolved
  local -A files=()
  for dir in "$(dirname "${BASH_SOURCE[0]}")/roles" "${AI_ROLES_DIR:-}"; do
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    root=$(realpath -- "$dir") || continue
    for f in "$dir"/*.md; do
      [ ! -L "$f" ] && [ -f "$f" ] || continue
      resolved=$(realpath -- "$f") || continue
      [[ "$resolved" == "${root%/}/"* ]] || continue
      name=$(basename -- "$f"); files[$name]=$resolved
    done
  done
  [ ${#files[@]} -gt 0 ] || return 0
  while IFS= read -r -d '' name; do printf '%s\0' "${files[$name]}"; done < <(
    printf '%s\0' "${!files[@]}" | sort -z
  )
}

# Deprecated Romanian role names remain accepted for old commands and runs.
ai_role_alias() {
  local role="${1%% —*}"
  case "$role" in
    cercetare) echo research ;;
    a-doua-parere|"a doua parere") echo second-opinion ;;
    verificare) echo verification ;;
    implementare) echo implementation ;;
    teste) echo tests ;;
    securitate) echo security ;;
    *) printf '%s\n' "$1" ;;
  esac
}
