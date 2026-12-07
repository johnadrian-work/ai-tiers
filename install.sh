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
echo "Done. Make sure \$HOME/.local/bin is in PATH."
echo "Verify: ai --help"
