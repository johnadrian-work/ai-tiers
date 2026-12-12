# ai-tiers

ai-tiers is a terminal harness for AI coding agents. It does two things:

- **One launcher (`ai`).** One menu launches the supported AI coding tools by tier, from paid cloud models to free local models.
- **A team workflow (`ai team`).** Claude Code becomes the project lead: it plans work and assigns roles to Codex, Antigravity, and local Qwen workers. Workers run in parallel. Claude is instructed to have a different agent check every patch and each claim it relies on. It records a verdict per checked claim: **confirmed**, **partial**, or **rejected**. It then asks for human approval and applies patches only after the human says yes.

Live tmux panels show the **PLAN**, **TEAM**, and task **DETAIL** alongside Claude. Write tasks (`--write`) use isolated Git worktrees. Saved runs preserve logs, patches, and verdicts; `ai stats` reports per-agent precision with claim counts.

**Why:** One agent checking another can catch mistakes a single agent misses. The human stays the decision maker. Review and approval are orchestrator instructions, not a mechanically enforced integration gate.

![First 15 seconds of a real ai-tiers screen recording on a demo repository](docs/media/aitiers-demo.gif)

[Watch or download the full 30-second demo (MP4)](docs/media/aitiers-demo.mp4). The animation previews the recording; GitHub does not play repository MP4 files inline.

## Available tiers

These are the tiers in the `ai` menu. Local tiers have no provider token fees and require your own hardware and server.

| Tier | Tool or model | How it runs |
|---|---|---|
| T1 | Claude Code | Native subscription CLI |
| T2 | Antigravity | Native Google CLI |
| T3 / T3+ | DeepSeek V4 Flash / Pro | OpenRouter through OpenCode |
| T4 | Qwen 2.5 Coder 14B | Local Ollama through OpenCode |
| T4+ | Configured local Qwen model | Local server through OpenCode |
| T5 / T5+ | GPT-5 / GPT-5 Pro | OpenRouter through OpenCode |
| T7 | Mistral Devstral 2 | OpenRouter through OpenCode |
| T8 | Codex | Native ChatGPT subscription CLI |
| T9 | Qwen Code | Native CLI with a configured local endpoint |

`ai gemini` also supports the legacy T2g fallback, which is hidden from the menu. T6 was removed.

## Screens and design references

![Focused team table illustrating agent roles, models, and verdicts](docs/media/aitiers-hero.webp)

**Team table:** A synthetic demo illustrates roles and the three verdict values; the agent names are illustrative.

![Whole team screen with plan, Claude, team roster, and task detail](docs/media/aitiers-team.webp)

**Whole team screen:** An earlier session shows the live tmux layout. Historical project labels and task content are not installation instructions.

<details>
<summary>Task lifecycle and configurator concept</summary>

![Task lifecycle design reference covering orchestrator, worker, and session states](docs/media/aitiers-lifecycle.webp)

**Task lifecycle:** This historical design reference mixes implemented states with proposals marked `NEW` and mockups. Some labels predate the current version. See [Team mode](docs/TEAM_MODE.md) for current behavior.

![Figma concept for a terminal configurator](docs/media/aitiers-config.webp)

**Configurator:** This was drawn in Figma and is not built. Configure the current tool through [`config.toml`](docs/CONFIG.md), not the pictured controls.

</details>

## Requirements

- **OS:** Linux or WSL2
- **System tools:** `bash >= 5`, `tmux >= 3.3`, `python3 >= 3.11`, `git`, `flock`, `curl`
- **AI CLIs:** [Claude Code](https://claude.com/claude-code) (`claude`, required as orchestrator) plus at least one worker CLI:
  - `codex` ([OpenAI Codex CLI](https://github.com/openai/codex))
  - `agy` (Google Antigravity CLI)
  - `qwen` (Qwen Code CLI with an OpenAI-compatible local endpoint)
  - or headless Claude workers (`w1`–`w4`, enabled in config)
- **Optional:** `fzf` (interactive project and role pickers), `lazygit` (`prefix g` Git drawer), `opencode` and `ollama` (for OpenRouter and local Ollama solo tiers), `cargo` (only if building the optional `aix` companion binary).

## Quickstart

1. **Clone and install** (idempotent: symlinks `bin/*` into `~/.local/bin/`):

   ```bash
   git clone https://github.com/johnadrian-work/ai-tiers.git
   cd ai-tiers
   ./install.sh
   ```

   Ensure `~/.local/bin` is on your `PATH`.

2. **Log in to Claude Code and at least one worker CLI:**

   ```bash
   claude auth login
   codex login          # creates ~/.codex/auth.json (required for team mode)
   # Optional: run `agy` once interactively in a real terminal for OAuth login
   ```

   `codex login` is required for `ai team`: `bin/ai-team` checks for `${CODEX_HOME:-~/.codex}/auth.json`, and sandboxed workers strip `OPENAI_API_KEY` via `env -i`. Exporting `OPENAI_API_KEY` is only passed through when invoking `ai codex` directly in solo mode (and does not satisfy the `ai team` login check).

3. **Create a default configuration and verify your environment:**

   ```bash
   ai init              # writes ~/.config/ai-tiers/config.toml (never overwrites)
   ai doctor            # checks OS, tools, config, enabled workers, and logins
   ```

   Use `ai init --non-interactive` to accept defaults (`sandbox = true`, `workers = ["codex", "agy"]`) without prompts, and `ai doctor --json` for machine-readable output.

4. **Start a team in any Git repository:**

   ```bash
   cd /path/to/your-repo
   ai team
   ```

   Select the workers, choose `[a]uto` or `[m]anual` roles, and enter a brief — for example:

   ```text
   Review the authentication middleware for token expiry and error-handling edge cases, add regression tests in an isolated patch, and verify the test suite passes.
   ```

   Claude builds a plan, dispatches workers via `ai-task`, cross-checks claims and patches with `ai-verdict`, writes a conclusion, and asks before integrating patches into your working tree. Type `/exit` in the Claude pane to close the team session.

## Permissions and sandbox

**Sandbox mode is on by default** (`sandbox = true` in `~/.config/ai-tiers/config.toml`, `AI_SANDBOX=1`). It applies to team **workers**; the **orchestrator (`claude`) keeps its normal Claude Code user permissions, environment, and configuration**, plus `--add-dir <run>` and pre-approved `Bash(ai-task:*)`, `Bash(ai-wait:*)`, and `Bash(ai-verdict:*)`.

Shared defenses across all workers in sandbox mode:

- **Clean environment (`env -i`):** workers start with an explicit allowlist of basic locale/path variables (`HOME`, `PATH`, `LANG`, `LC_ALL`, `TERM`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR` if set, and `AI_TASK_MARK`, plus `CODEX_HOME` for `codex` and generated `OPENAI_*` values for `qwen`). Session tokens, SSH/D-Bus sockets, tmux variables, `AI_RUN`, `AI_PROJECT`, and API keys are stripped.
- **Git guard (detective only):** `ai-task` records repository status, `HEAD`, and dirty file hashes before and after each task and **reports** changes after execution; it does not block or revert writes.

Per-backend restrictions in sandbox mode (`AI_SANDBOX=1`):

- **`codex`:** runs under a native `[permissions]` profile (`permissions.ai-task` from `share/codex-permissions.py`) extending `:read-only` (read-only tasks) or `:workspace` (`--write` in an isolated Git worktree created from `HEAD`), with `--ignore-user-config`, `--ignore-rules`, `approval_policy="never"`, and `trust_level="untrusted"` on the project/workdir. Denies paths listed in `share/sandbox-deny.txt` (`~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.git-credentials`, `.env*`, sibling `~/.ai-runs`, `$CODEX_HOME`, etc.).
- **Headless Claude workers (`w1`–`w4`):** run with `--restricted`, `--safe-mode`, `--setting-sources ''`, empty strict MCP config, `--disable-slash-commands`, `--permission-prompts none`, `disableAllHooks: true`, and `permissions.deny` `Read(...)` rules from `share/sandbox-deny.txt`. Read-only tasks limit tools to `Read,Glob,Grep` in `plan` mode; `--write` tasks run in an isolated Git worktree with `Edit,Write,Bash` (`acceptEdits`) under Claude's OS sandbox (`enabled: true`, `failIfUnavailable: true`, `allowUnsandboxedCommands: false`, `filesystem.denyRead`). On Linux, `network.allowAllUnixSockets: true` disables the Unix-socket seccomp filter; live network isolation is unverified.
- **`agy` and `qwen`:** receive plan-mode CLI flags only (`agy --mode plan`, `qwen --approval-mode plan`) on top of `env -i`, with **no secret deny-list (`share/sandbox-deny.txt`), no disabled user config/MCP/browser flags, and no OS-level isolation**. `--write` is rejected (`rc=2`) while sandbox mode is on, and the Git guard only reports working-tree changes after execution.

See [docs/TEAM_MODE.md](docs/TEAM_MODE.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for full details and measured isolation limits across all backends.

**Switching to free mode** (gives workers your full shell environment, user config, MCPs, browser, and `--write` access for any worker, with read-only enforced only by prompt instructions):

- Permanently in `~/.config/ai-tiers/config.toml`:

  ```toml
  sandbox = false
  ```

- For a single invocation (environment variables always override `config.toml`):

  ```bash
  AI_SANDBOX=0 ai team
  ```

## Where results land

Every team run writes its artifacts outside your repository under:

```text
~/.ai-runs/<project>/<YYYY-MM-DD-HHMMSS>/
```

Nothing is committed to your working branch automatically. Key files inside each run directory:

- `brief.md` — the brief (and optional `todos.md`) that started the run.
- `plan.md` — the orchestrator's live checklist shown in the `PLAN` pane.
- `conclusion.md` — final synthesis, verified findings, patch list, and recommendation.
- `patches/<agent>-<N>.diff` — binary-safe Git patches from `--write` tasks (backed by local Git branches `ai/<run>/<agent>-<N>`).
- `verdicts.jsonl` — structured verification verdicts recorded by the orchestrator (`ai stats [project]` aggregates worker accuracy from `.tasks` ledgers and `verdicts.jsonl`).
- `<agent>.log`, `<agent>.tasks`, `<agent>.last.md` — full worker logs, task ledger, and last final response.

## Usage and team controls

```text
ai                          # interactive project picker → solo or team mode
ai init [--non-interactive] # generate ~/.config/ai-tiers/config.toml
ai doctor [--json]          # verify tools, config, workers, and logins
ai team [dir]               # launch team mode directly in dir (default: cwd)
ai claude | codex | agy     # launch a solo CLI directly (shortcuts: c, cx, agy, 1, 2, 8)
ai deepseek | chatgpt | mistral | qwen  # solo OpenRouter / Ollama tiers via opencode
ai status                   # check OpenRouter credit and local Ollama health
ai stats [project]          # worker precision statistics from team verdicts
ai tokens                   # token usage summary (aix + ccusage)
ai version | ai --help      # version and full CLI reference
```

Inside a team tmux session (`prefix` is your configured tmux prefix, typically `Ctrl-b`):

| Key | Action |
|---|---|
| `prefix y` | Pin a specific worker in `DETAIL` (empty Enter returns to auto-follow) |
| `prefix u` | Jump to the next worker needing attention (unseen failed → unseen done → stalled) |
| `prefix b` | Open the full brief in a popup |
| `prefix t` | Toggle compact `focus` layout |
| `prefix g` | Open `lazygit` (or `git status`) in a popup |
| `prefix e` | Open a shell popup in the project directory |
| `prefix z` | Zoom / unzoom the active pane |
| `prefix d` | Detach (`tmux attach -t ai-<project>-<HHMMSS>` to reattach) |

Select the initial layout with `AI_LAYOUT=plan-top|classic|focus` (default: `plan-top`) and the color theme with `AI_THEME=<name>` from `share/themes/` (for example `catppuccin` or `emerald`).

## Optional integrations

All personal and environment-specific integrations live outside the repository under `${XDG_CONFIG_HOME:-~/.config}/ai-tiers/`. See [docs/CONFIG.md](docs/CONFIG.md) for the full configuration schema.

### Local Qwen endpoint

Point `qwen` (team worker and solo `T4+`/`T9` tiers) at any OpenAI-compatible local server (such as `llama.cpp`, `llama-swap`, or `vLLM`):

```toml
# ~/.config/ai-tiers/config.toml
[qwen]
url = "http://localhost:8080/v1"
model = "your-model-id"
```

`qwen` stays disabled in `ai doctor` and `ai team` until `[qwen] url` is configured. `config-templates/opencode.json` provides a starter template for `~/.config/opencode/opencode.json`.

### Memory connector and `aix`

When a team session finishes with a non-empty conclusion, `ai-tiers` can pass it to an external memory CLI. This is **disabled by default**, even when `aix` is installed:

```toml
[memory]
enabled = true
command = "aix remember"
```

Any executable on `PATH` (or absolute executable path) that accepts `-p PROJECT -t TAGS -i 6 CONTENT` works.

`aix` is an optional Rust companion binary under `tools/aix/` (session history in SQLite, local todos, OpenRouter balance, Claude token summaries, and an optional HTTP memory client). Build it separately if you want it:

```bash
cd tools/aix
cargo test --release
cargo build --release
cp target/release/aix ~/.local/bin/aix
```

### Lifecycle hooks and custom roles

- **Hooks:** place executable scripts under `~/.config/ai-tiers/hooks/team-finished` or `~/.config/ai-tiers/hooks/verdict-recorded` (20-second timeout; hook failures never change the main command's exit code). See [docs/CONFIG.md](docs/CONFIG.md) for positional arguments and environment variables.
- **Custom roles:** set `roles_dir = "/path/to/roles"` in `config.toml` using the `NN-slug.md` convention (line 1 = label, line 3+ = instructions). Matching basenames override bundled roles in `share/roles/`.
- **Optional `.env` file:** set `env_file = "/path/to/optional.env"` in `config.toml` to source API keys such as `OPENROUTER_API_KEY` (loaded only when explicitly configured; use a trusted `chmod 600` file).

## Documentation

- [docs/CONFIG.md](docs/CONFIG.md) — `config.toml` schema, environment precedence, memory connector, and hooks
- [docs/TEAM_MODE.md](docs/TEAM_MODE.md) — team workflow, `--write` worktrees, phases, layout presets, sandbox details, and known limits
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — component architecture, run-directory file contract, concurrency, and security model
- [AGENTS.md](AGENTS.md) — contributor and AI-agent guidelines and verification commands

## Terms of service

`ai-tiers` runs the unmodified official CLIs using each user's own login. It never extracts, proxies, or shares OAuth tokens or provider credentials. Each user remains solely responsible for complying with the terms of service of their own providers, regions, and plan types (for example, Anthropic consumer terms for some regions restrict use to non-commercial purposes).

## License

MIT — see [LICENSE](LICENSE).
