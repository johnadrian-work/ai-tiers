# AGENTS.md

Repository rules for AI agents editing `ai-tiers`.

## Project and language

- This is a **public MIT-licensed project** (see [LICENSE](LICENSE)).
- Use **English only** in all code, comments, commit messages, documentation, and tests.

## Public hygiene

Never commit personal or private infrastructure data to this repository:

- No personal names, private hostnames, or non-placeholder email addresses.
- No private IP addresses (CGNAT / RFC 6598 or RFC 1918 LAN ranges).
- No references to private or internal services.
- No absolute home directory paths (use `~`, `$HOME`, or placeholders such as `/path/to/...`).
- Keep personal integrations strictly outside the repository, configured through `${XDG_CONFIG_HOME:-~/.config}/ai-tiers/` (`config.toml`, `hooks/`, and `roles_dir`). See [docs/CONFIG.md](docs/CONFIG.md).

## Editing discipline

- Make minimal, surgical changes that stay within the requested scope.
- Do not change run-directory file formats (`team.env`, `.tasks`, `.status`, `.cur`, `verdicts.jsonl`, `plan.md`) without updating tests and documentation together.
- Update [docs/TEAM_MODE.md](docs/TEAM_MODE.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), or [docs/CONFIG.md](docs/CONFIG.md) when behavior, flags, or contracts change.

## Verification before finishing

Workers must run `scripts/ci-local.sh` before handing over a patch and report its last lines.

Run the relevant verification commands and report exact results before claiming work is done:

```bash
# Shell lint
shellcheck -S warning \
  bin/ai bin/ai-task bin/ai-team bin/ai-pane bin/ai-verdict \
  bin/ai-wait bin/ai-claude-state bin/tswitch \
  share/config.sh install.sh scripts/check-public-tree.sh tests/*.sh

# Python syntax and unit checks
python3 -m py_compile \
  share/md-render.py tests/test-md-render.py tests/test-theme-contrast.py \
  tests/test-pane-redraw.py tests/test-pane-content.py \
  share/setup.py tests/test-setup.py \
  share/config.py share/connectors.py tests/test-config.py \
  share/phases.py tests/test-phases.py \
  share/team-render.py bin/ai-stats bin/ai-agy-stream \
  share/ai-background.py share/codex-permissions.py tests/test-codex-sandbox.py
python3 -I tests/test-codex-sandbox.py --unit-only
python3 -I tests/test-pane-content.py
python3 -I tests/test-config.py
python3 -I tests/test-setup.py
python3 -I tests/test-pane-redraw.py
python3 -I tests/test-md-render.py
python3 -I tests/test-theme-contrast.py

# Shell and tmux suites
tests/test-ai.sh
tests/test-team.sh
tests/test-layout.sh
tests/test-presets.sh
tests/test-public-tree.sh

# Rust companion binary and audit regressions
(cd tools/aix && cargo test && cargo build)
python3 -I tests/test-audit.py

# Public-tree hygiene scan (must report zero matches on any file you add or edit)
scripts/check-public-tree.sh
```
