#!/bin/bash
# Idempotent installer — symlinks bin/* into ~/.local/bin/
# Safe to re-run after every git pull.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="${HOME}/.local/bin"

mkdir -p "$TARGET_DIR"

for src in "$REPO_ROOT/bin/"*; do
  [ -f "$src" ] || continue   # commands only: bin/__pycache__/ (python cache) is not one
  name="$(basename "$src")"
  dst="$TARGET_DIR/$name"

  # Already a symlink pointing at us → nothing to do.
  if [ -L "$dst" ] && [ "$(readlink -f "$dst")" = "$(readlink -f "$src")" ]; then
    echo "  ok   $dst -> $src"
    continue
  fi

  # File exists but isn't our symlink → back it up before replacing.
  if [ -e "$dst" ] && [ ! -L "$dst" ]; then
    bak="${dst}.pre-ai-tiers.$(date +%Y%m%d-%H%M%S)"
    mv "$dst" "$bak"
    echo "  bak  $dst -> $bak"
  fi

  ln -sfn "$src" "$dst"
  echo "  link $dst -> $src"
done

# Links into this repo that no longer point at a command (removed script, or a directory
# linked by an older install.sh) → remove, so ~/.local/bin holds only live commands.
for dst in "$TARGET_DIR"/*; do
  [ -L "$dst" ] || continue
  tgt="$(readlink "$dst")"
  case "$tgt" in
    "$REPO_ROOT/bin/"*) [ -f "$tgt" ] || { rm "$dst"; echo "  rm   $dst -> $tgt (no longer a command)"; } ;;
  esac
done

echo ""
missing=()
for prerequisite in bash tmux python3 git flock curl; do
  command -v "$prerequisite" >/dev/null || missing+=("$prerequisite")
done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "Missing system prerequisites: ${missing[*]}"
  echo "Run: sudo apt update && sudo apt install -y bash tmux python3 git util-linux curl ca-certificates"
fi
cat <<'NEXT'
Next steps:
  1. Add commands to this shell: export PATH="$HOME/.local/bin:$PATH"
     Add the same line to ~/.bashrc for future Bash sessions.
  2. Install and log in to Claude Code (required lead) and one worker.
     Accounts and official installers: README.md, Getting started, step 3.
     Easiest minimum: Claude Code plus w1 (reuses the Claude login).
  3. Run ai init; choose workers you can use and keep the sandbox on.
  4. Run ai doctor; resolve each FAIL before starting.
  5. In a Git repository, run ai team.
No packages or AI CLIs were downloaded. Run ai doctor to check required versions.
NEXT
