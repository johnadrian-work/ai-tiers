# ai-tiers

**First visit?** Follow [Getting started](#getting-started) for packages, accounts, login, and your first team.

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

## Getting started

Use Ubuntu 24.04 or newer, either directly or inside WSL2. Run these commands in the Ubuntu terminal, not PowerShell.

1. **Install the system packages.**

   ```bash
   sudo apt update
   sudo apt install -y bash tmux python3 git util-linux curl ca-certificates
   ```

   Required versions: Bash 5+, tmux 3.3+, Python 3.11+. The installer does not download packages or AI tools.
   In a container where you are root and sudo is not installed, run the same commands without sudo.

2. **Clone the repository and link the commands.**

   ```bash
   git clone https://github.com/johnadrian-work/ai-tiers.git
   cd ai-tiers
   ./install.sh
   export PATH="$HOME/.local/bin:$PATH"
   ai --help
   ```

   Add the same `export PATH="$HOME/.local/bin:$PATH"` line to `~/.bashrc` for future Bash sessions.
   Keep the checkout: the installed commands are links into it.

3. **Accounts: what you need and when.**

   ai-tiers is free MIT software. AI providers can charge separately.
   Set up Claude Code before your first team. Set up other tools only when you choose their workers or solo tiers.
   Installer links below are the vendors' instructions; ai-tiers does not bundle these CLIs.

   | Tool | Account or key | Cost | Install | Log in or configure | Check |
   | --- | --- | --- | --- | --- | --- |
   | Claude Code (`claude`), required lead; also `w1`–`w4` | Anthropic subscription with Claude Code access, or Anthropic API billing | Subscription limits or API usage charges | [Official installation](https://code.claude.com/docs/en/setup) | Run `claude`, then type `/login` and follow the browser flow. CLI alternative: `claude auth login`. | `claude --version`; `claude auth status`; `ai doctor` |
   | Codex (`codex`), optional worker | ChatGPT subscription with Codex access | Subscription limits apply; API billing is separate | [Official installation](https://github.com/openai/codex#installing-and-running-codex-cli) | `codex login` | `codex --version`; `codex login status`; `ai doctor` |
   | Antigravity (`agy`), optional worker | Google account | Free quota or paid plan; check [current availability](https://antigravity.google/docs/cli) | [Official CLI installation](https://antigravity.google/docs/cli) | Run `agy` interactively and complete Google login. | `agy --version`; `ai doctor` checks the token file only, not its validity. |
   | Qwen local, optional | No provider account for a local model | No provider fee; requires local compute and model storage | [Qwen Code installation](https://qwenlm.github.io/qwen-code-docs/en/users/quickstart/) for team `qwen`; [OpenCode installation](https://opencode.ai/docs/) and [Ollama installation](https://docs.ollama.com/quickstart) for solo `ai qwen` | Solo: configure `~/.config/opencode/opencode.json` from `config-templates/opencode.json`; run `ollama pull qwen2.5-coder:14b`, then `ai qwen`. Team: run an OpenAI-compatible local server; set `[qwen] url` and `model` in config. No browser login. | Solo: `ollama list`. Team: `curl -fsS <your-url>/models`, then `ai doctor`. |
   | OpenRouter solo tiers, optional | OpenRouter account and API key | Per-token charges; varies by model | [OpenCode installation](https://opencode.ai/docs/) | Create a key in [OpenRouter settings](https://openrouter.ai/settings/keys). Run `export OPENROUTER_API_KEY="your-key"`, or put `OPENROUTER_API_KEY=...` in a private env file and set `env_file` in config. | `opencode --version`; `ai` shows provider status/credit. |

   For team Codex, `codex login` must create a non-empty `${CODEX_HOME:-~/.codex}/auth.json`.
   An exported `OPENAI_API_KEY` alone does not enable this worker: sandboxed team workers strip inherited API keys.
   An exported `ANTHROPIC_API_KEY` alone cannot authenticate sandboxed Claude workers (`w1`–`w4`): their environment strips it. Run `claude auth login` to save a login.
   For local team Qwen, the default model ID is `qwen-35b-agent`; change it to an ID returned by your server.
   The launcher supplies `OPENAI_BASE_URL`, `OPENAI_MODEL`, and the placeholder `OPENAI_API_KEY=local` to Qwen Code.
   See [configuration](docs/CONFIG.md) for `QWEN_LOCAL_URL`, `QWEN_LOCAL_MODEL`, and private env files.

4. **Choose the minimum working setup: Claude Code plus one worker.**

   The easiest worker is `w1`: it reuses your Claude Code installation and login. No second provider account is needed.
   Both lead and worker consume your Anthropic allowance.
   For a separate provider, install Codex and complete `codex login` before enabling it.
   Leave optional tools disabled until you need them.

5. **Choose workers and check readiness.**

   ```bash
   ai init
   ai doctor
   ```

   Without any AI tool installed, ai doctor exits 1 and names the missing Claude Code CLI; this is expected.

   For the minimum setup, answer **n** for Codex, Antigravity, and Qwen; **y** for `w1`; **n** for `w2`–`w4`.
   Press Enter to keep the sandbox on.
   `ai init` creates `~/.config/ai-tiers/config.toml` and never overwrites an existing file.
   If the file exists, edit its `workers` list directly.

   Resolve every `FAIL` using its printed command or URL, then rerun `ai doctor`.
   `PASS` confirms a check; `WARN` means unverified; `SKIP` means not checked.
   Antigravity's token-file warning does not prove login works. Test `agy` interactively.
   An unconfigured Qwen endpoint is skipped; configure it before selecting Qwen for a team.

   For automation, `ai init --non-interactive` enables only installed `codex`, `agy`, and `qwen` CLIs.
   It enables none when those CLIs are absent. It does not confirm their login or model readiness.
   Use `ai doctor --json` for structured diagnostics.

6. **Run a tiny first task in a Git repository.**

   ```bash
   cd /path/to/any-git-repo
   ai team
   ```

   Use a repository you can experiment with. Select your worker by number if it is not already marked `[x]`.
   `[-]` means unavailable; its reason appears beside it. Press Enter to continue.
   With no selected workers, Claude starts solo.
   Press Enter for automatic roles. At the brief prompt, type:

   ```text
   Ask one worker to review README.md for one unclear instruction. Show the suggested wording. Do not edit files until I approve.
   ```

   Do not submit an empty brief unless the repository has `todos.md`.
   The tmux workspace opens with Claude, a plan, team status, and worker detail.
   While workers run, watch their status and logs. A quiet worker may still be processing.
   Read Claude's proposal in the CLAUDE pane. Type approval there only after reviewing the proposed change.
   Respond to any Claude Code permission prompt using its displayed choices.
   Type `/exit` in that pane to end the run.
   `Ctrl-b d` detaches while work continues; use `tmux attach` to return.
   See [team controls](docs/TEAM_MODE.md) for pane navigation.

### If something fails

| Symptom | Next action |
| --- | --- |
| `ai: command not found` after installation | Run `export PATH="$HOME/.local/bin:$PATH"`. Add it to `~/.bashrc`, then run `ai --help`. |
| A system tool is missing or too old | Repeat step 1 on Ubuntu 24.04 or newer. Run `ai doctor` to check versions. |
| Claude is installed but doctor reports `not logged in` | Run `claude`, type `/login`, and finish authentication. The menu's `installed` label confirms installation only. |
| Codex shows `not logged in` despite `OPENAI_API_KEY` | Run `codex login`, then `codex login status` and `ai doctor`. Use the same `CODEX_HOME` throughout. |
| No worker is usable, or team starts Claude solo | Edit `workers = ["w1"]` in config for the minimum setup. Run `ai doctor`, then `ai team`. For Qwen, start its server and configure the model first. |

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
