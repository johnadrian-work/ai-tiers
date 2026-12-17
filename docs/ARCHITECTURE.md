# `ai-tiers` — Architecture and Design Decisions

> Version: **0.47.0** · Source of truth: `bin/`, `share/`, and `tools/aix/`. If this document and the code disagree, the code is authoritative.

---

## 1. Purpose and Scope

`ai-tiers` is a Linux / WSL2 multi-CLI AI launcher and `tmux` team orchestrator. One entry point (`ai`) covers three capabilities:

1. **Solo tier launcher (`T1`–`T9`)**: routes directly to native subscription CLIs (`claude`, `agy`, `codex`), pay-per-token OpenRouter models via `opencode`, and optional local models (Ollama or any OpenAI-compatible server). Users pick the tier manually from live status pills; there is no automatic fallback chain (`bin/ai`).
2. **Team mode (`ai team [dir]`)**: launches a `tmux` workspace where `claude` orchestrates headless worker CLIs (`codex`, `agy`, `qwen`, and optional headless Claude workers `w1`–`w4`), dispatches background tasks, isolates edits in Git worktrees, records verification verdicts, and tracks worker accuracy (`bin/ai-team`, `bin/ai-task`, `bin/ai-wait`, `bin/ai-verdict`, `bin/ai-stats`, `bin/ai-pane`).
3. **Optional companion CLI (`aix`)**: daemonless Rust binary (`tools/aix/`) for local SQLite session history and todos, cross-terminal session focus/watch, OpenRouter credit checks, Claude token usage summaries, and an optional HTTP memory client.

---

## 2. Components

### 2.1. Configuration, Setup, and Connectors (`share/config.py`, `share/config.sh`, `share/setup.py`, `share/connectors.py`)

- **`share/config.py` + `share/config.sh`**: validates `${XDG_CONFIG_HOME:-~/.config}/ai-tiers/config.toml` using Python 3.11 `tomllib`. Rejects unknown keys, wrong types, NUL bytes, and unknown worker names (exit code `2`). Emits shell-quoted Bash assignments evaluated by `ai_load_config`; Bash never evaluates raw TOML. Precedence: explicit environment variable (including empty) > `config.toml` > built-in default. See [docs/CONFIG.md](CONFIG.md) for the full key and environment-variable table.
- **`share/setup.py`**: implements `ai init [--non-interactive]` (writes a commented `0600` `config.toml` via symlink-safe `dir_fd` creation; never overwrites existing files) and `ai doctor [--json]` (checks OS, `bash >= 5`, `tmux >= 3.3`, `python3 >= 3.11`, `git`, `flock`, `curl`, config validity, and enabled worker binaries/logins/endpoints).
- **`share/connectors.py`**: runs optional post-run integrations without affecting caller exit codes (20-second timeout, process-group kill on timeout, output suppressed, at most one warning on stderr):
  - **Memory connector:** disabled by default (`memory.enabled = false`). When enabled with `memory.command`, splits the command via `shlex.split` (no shell expansion) and passes up to 20,000 bytes of `conclusion.md` on team exit.
  - **Lifecycle hooks:** runs executable `${XDG_CONFIG_HOME:-~/.config}/ai-tiers/hooks/team-finished` and `verdict-recorded` directly without a shell wrapper.

### 2.2. Solo Launcher (`bin/ai` and `bin/tswitch`)

- **`bin/ai`**: dispatches `doctor` and `init` straight to `share/setup.py`; loads configuration via `ai_load_config`; optionally sources `env_file` only when configured; dispatches `team` to `bin/ai-team`; offers an interactive `fzf` Git-repository project picker on bare `ai`; probes tier health and launches the chosen CLI as a foreground child so the `EXIT` trap closes the optional `aix` session once while preserving the CLI's exit code.
- **Non-tier subcommands**: `init`, `doctor`, `team [dir]`, `status`/`s`/`--status` → `tswitch`, `stats`/`st` → `ai-stats`, `tokens`/`tok`/`usage` → `aix tokens --by-project` + `npx -y ccusage@latest`, `version`/`-v`/`--version`, `help`/`-h`/`--help`. Unknown first arguments exit with code `2`.
- **`bin/tswitch`**: quick health check for OpenRouter credit (`T3`) and local Ollama (`T4`, `http://localhost:11434/api/tags`).

#### Solo tiers in `bin/ai`

| Tier | Command / shortcuts | Launched command | Backend |
|---|---|---|---|
| **T1** | `claude`, `c`, `1` | `claude` | Native subscription CLI |
| **T2** | `antigravity`, `agy`, `2` | `agy` | Native Google Antigravity CLI |
| **T2g** | `gemini`, `g` *(hidden fallback)* | `gemini` | Legacy `gemini-cli` |
| **T3** | `deepseek`, `ds`, `d`, `3` | `opencode -m openrouter/deepseek/deepseek-v4-flash` | OpenRouter |
| **T3+** | `deepseek-pro`, `dsp`, `dp` | `opencode -m openrouter/deepseek/deepseek-v4-pro` | OpenRouter |
| **T4** | `qwen`, `q`, `4` | `opencode -m ollama/qwen2.5-coder:14b` | Local Ollama (`:11434`) |
| **T4+** | `qwen-power`, `qp`, `power` | `opencode -m "llamaswap/$QWENCODE_MODEL"` *(2s probe)* | Configured `[qwen] url` |
| **T5** | `chatgpt`, `gpt`, `cg`, `5` | `opencode -m openrouter/openai/gpt-5` | OpenRouter |
| **T5+** | `chatgpt-pro`, `gpt-pro`, `cgp`, `5p` | `opencode -m openrouter/openai/gpt-5-pro` | OpenRouter |
| **T7** | `mistral`, `devstral`, `m`, `7` | `opencode -m openrouter/mistralai/devstral-2512` | OpenRouter |
| **T8** | `codex`, `cx`, `x`, `8` | `codex` | Native OpenAI Codex CLI |
| **T9** | `qwen-code`, `qc`, `9` | `qwen --auth-type openai` *(2s probe)* | Configured `[qwen] url` |

*(Tier `T6` was removed in 0.21.3 when OpenRouter retired its `:free` slug.)*

### 2.3. Team Orchestration (`bin/ai-team`, `bin/ai-claude-state`, `bin/ai-pane`, `share/team-render.py`, `share/phases.py`)

- **`bin/ai-team`**:
  - Runs the interactive wizard (worker checklist filtered by `workers` config, `[a]uto` / `[m]anual` roles merged from `share/roles/` and optional `roles_dir` via `ai_role_files()`, sandbox mode display/prompt, readline brief + optional `todos.md`).
  - Creates a unique run directory `~/.ai-runs/<project>/<YYYY-MM-DD-HHMMSS>[-N]`, generates `orchestrator.md`, `hooks.json`, `orchestrator.sh`, `brief-view.sh`, `brief-popup.sh`, `layout.sh`, `focus.sh`, and `bar.sh`.
  - Creates a 5-pane `tmux` session supporting `plan-top` (default), `classic`, and `focus` presets. `layout.sh` serializes geometry updates with `layout.lock`, runs on `window-resized`, and defers updates via `layout.pending` while a pane is zoomed.
  - Loads a color theme from `share/themes/<name>.sh` via `share/theme.sh` (`AI_THEME`) and propagates it to all panes and `bar.sh`.
  - On `claude` exit, invokes `share/connectors.py`, waits for Enter on non-zero exit so errors remain visible, and closes the `tmux` session.
- **`bin/ai-claude-state`**: session-scoped Claude Code hook (`--settings <run>/hooks.json`). Updates `claude.status`, `@st`, and terminal `BEL` on `UserPromptSubmit`, `Stop`, `StopFailure`, and `Notification` (`permission_prompt|idle_prompt`), and updates `claude.phase` from `PreToolUse` `Bash` commands (`ai-task`, `ai-wait`, `ai-verdict`, `git merge|cherry-pick|apply`).
- **`bin/ai-pane` + `share/team-render.py` + `share/phases.py`**:
  - `ai-pane` is read-only over task state; it writes only `tmux` options (`@label`, `@st`, `@color`, `@team_focus`, `@team_pin`, `@team_attention`) and atomic `<agent>.<task>.seen` acknowledgment markers.
  - DETAIL redraw signatures include the task number, start time, log offset, prompt, and final answer. Completion acknowledgments require a numeric task number.
  - `ai-pane --roster` feeds exactly 10 TSV fields (`agent, state, task, start, end, queue, role, model, unseen, phase`) to `share/team-render.py`, which computes Unicode display-cell widths, drops `PHASE` (`< 79` cols), `ROLE` (`< 66`), and `MODEL` (`< 86`), and folds low-priority rows when height is tight.
  - `share/phases.py watch` observes `<agent>.log` every 50 ms under the agent lock and appends JSONL phase transitions to `<agent>.phases` (`reading`, `searching`, `analyzing`, `editing`, `testing`, `answer`).

### 2.4. Task Execution, Background Supervision, Verdicts, and Stats

- **`bin/ai-task`**: dispatches one headless worker task (`--write`, `--bg`, `--continue`, `--role`, `--model`). Serializes per-agent access via `flock` on `$AI_RUN/<agent>.lock` (FD 9, closed in worker with `9>&-`), enforces `AI_QUEUE_MAX_WAIT` (`1800`s, exit `75`), writes `<agent>.tasks`, runs stall watchdog (`AI_STALL_SECS=90`), enforces `timeout -k 10 $AI_TASK_TIMEOUT` (`900`s) verified with `EPOCHREALTIME`, detects `quota` failures, cleans up descendants and `setsid` orphans via `AI_TASK_MARK`, runs `check_git()` change detection, and manages `--write` worktrees via `safe_git()`.
  - Task finalization appends the log footer before publishing terminal status.
- **`bin/ai-agy-stream`**: filters `agy --output-format stream-json` into single-line step logs, writes the final response to `<agent>.last.md`, and stages `conversation_id` into `<agent>.session.new` only on `status == "SUCCESS"` with non-empty output (promoted by `ai-task` only on pipeline `rc=0`).
- **`bin/ai-wait` + `share/ai-background.py`**:
  - `start` creates `$AI_RUN/jobs/<agent>.<id>/`, writes `submitted`, and starts `supervise` in its own session (`start_new_session=True`).
  - `supervise` spawns `ai-task` with `AI_TASK_JOB` and `AI_TASK_BG=1`, polls the owning `tmux` server PID and session ID every second, and escalates `HUP` → 5s → `TERM` → 2s → `KILL` on 3 consecutive failures or signal.
  - `wait` snapshots unreported jobs and consumes each at most once via non-blocking `flock` on `report.lock` (`LOCK_EX | LOCK_NB`).
- **`bin/ai-verdict`**: validates agent, team membership, and completed task status (`done|failed|timeout|interrupted|quota` in `<agent>.tasks`); deduplicates and appends to `<agent>.log` and `verdicts.jsonl` under `verdict.lock`; invokes the `verdict-recorded` hook via `share/connectors.py` (plus optional legacy `AI_SELF_IMPROVE` script when explicitly configured).
- **`bin/ai-stats`**: aggregates `<agent>.tasks` and `verdicts.jsonl` under `$AI_RUNS_DIR` (`~/.ai-runs`), computing `(confirmed + 0.5 * partial) / n` per worker and per `worker/model`. Never parses `.log` files.

### 2.5. Agent Registry (`share/agents.tsv` and `share/agents.sh`)

- `share/agents.tsv` lists all known worker names (`codex`, `agy`, `qwen`, `w1`–`w4`).
- `share/agents.sh` filters `w1`–`w4` using `AI_CLAUDE_WORKERS` (default `0`, valid `0..4`; derived automatically from `workers` in `config.toml` when `AI_CLAUDE_WORKERS` is unset).
- `ai-team`, `ai-task`, and `ai-verdict` load the filtered list; `ai-stats`, `ai-pane`, and `share/ai-background.py` read the full `share/agents.tsv` so historical statistics and UI whitelists remain valid even after disabling Claude workers.

### 2.6. Companion Binary (`tools/aix/`)

- Single Rust binary built separately with `cargo` (`rustls-tls`, bundled `rusqlite`, no daemon).
- Stores local `sessions` and `todos` in `~/.local/share/ai-tiers/history.db` (SQLite WAL mode, `foreign_keys = ON`, schema version `3` via `PRAGMA user_version`).
- Reads `~/.claude/projects/*/*.jsonl` read-only for `aix tokens` (filtering each event by RFC 3339 timestamp when `--days N > 0`) and `/proc/<pid>` for `aix focus`, `aix watch`, and stale-PID cleanup on `aix session start`.
- Optional remote memory/notes commands require explicit environment configuration (no hardcoded server URL or key).

---

## 3. Task Execution Pipeline

```text
  [CLAUDE · orchestrator]
       │
       │ 1. ai-task --bg [--write] [--continue] [--role R] [--model M] AGENT "PROMPT"
       ▼
  [bin/ai-task (--bg)] ──► [share/ai-background.py start]
       │                         │ creates $AI_RUN/jobs/<agent>.<id>/ + submitted
       │                         │ spawns detached supervisor (start_new_session=True)
       │◄── stdout: queued notice (returns immediately)
       │                         │
       │                         ▼
       │                  [supervise (polls tmux owner every 1s)]
       │                         │ runs ai-task with AI_TASK_JOB + AI_TASK_BG=1
       │                         ▼
       │                  [bin/ai-task (worker execution)]
       │                    ├─ flock($AI_RUN/<agent>.lock, FD 9), max AI_QUEUE_MAX_WAIT
       │                    │    on timeout: reserve #n under tasks.lock, record queue-timeout, rc 75
       │                    ├─ reserve #n + start under <agent>.tasks.lock → write jobs/.../n
       │                    ├─ resolve role (<agent>.role > team.env) & --continue (<agent>.session)
       │                    ├─ [--write]: git worktree add $AI_RUN/wt/<agent>-<n>
       │                    │             record trusted_gitdir + $wt/.git fingerprint
       │                    ├─ write started, .prompt, .log header, .cur, running status
       │                    ├─ start watch_log (stall watchdog) + share/phases.py watch
       │                    ├─ run worker (9>&-, env -i in sandbox, timeout -k 10 $AI_TASK_TIMEOUT)
       │                    ├─ verify real timeout (EPOCHREALTIME) + reap AI_TASK_MARK orphans
       │                    ├─ promote <agent>.session (rc=0, read-only)
       │                    ├─ finish(): safe_git finalize_write (patch + commit + rm wt)
       │                    │            + stop watchers + check_git + ledger outcome + status
       │                    └─ complete() [EXIT, under FD 9]: atomic jobs/.../result then jobs/.../rc
       │
       │ 2. ai-wait any|all [--checkin 180] [agent...]
       ▼
  [share/ai-background.py wait]
       │ snapshots unreported jobs; per job: flock(report.lock, LOCK_EX | LOCK_NB)
       │ prints result → flush → touch reported → rc 0 (or rc 3 at check-in)
       ▼
  [CLAUDE · orchestrator] ──► independent review task ──► ai-verdict
       │
       ▼
  [bin/ai-verdict]
       ├─ validates agent, team.env, finished task in ledger
       ├─ flock(verdict.lock): dedup + append <agent>.log + append verdicts.jsonl
       └─ runs optional verdict-recorded hook via share/connectors.py
```

---

## 4. Security and Isolation Architecture

**Default in 0.42.0: `sandbox = true` (`AI_SANDBOX=1`).** Sandbox mode applies to team workers; the orchestrator (`claude`, launched by `bin/ai-team`) keeps its normal Claude Code user permissions and environment, plus `--add-dir <run>` and pre-approved `Bash(ai-task:*)`, `Bash(ai-wait:*)`, and `Bash(ai-verdict:*)`. Free mode (`sandbox = false` / `AI_SANDBOX=0`) inherits the user environment (stripping internal `AI_*` variables), bypasses worker sandboxes/approvals, allows `--write` for all workers, and relies on prompt instructions for read-only tasks. Worktree finalization (`safe_git`) and tmux anti-injection apply in both modes.

### 4.1. Environment isolation (`AI_SANDBOX=1`)

Workers launch via `env -i` with a strict allowlist: `HOME`, `PATH`, `LANG`, `LC_ALL`, `TERM`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR` (only if set) plus `AI_TASK_MARK`. Controlled additions: `CODEX_HOME` for `codex`; generated `OPENAI_BASE_URL`, `OPENAI_API_KEY=local`, `OPENAI_MODEL` for `qwen`. Orchestrator and host secrets (`TMUX`, `SSH_AUTH_SOCK`, `DBUS_SESSION_BUS_ADDRESS`, `AI_RUN`, `AI_PROJECT`, API keys) are excluded.

### 4.2. Shared secret deny list (`share/sandbox-deny.txt`)

Used fail-closed by Codex and headless Claude workers (`w1`–`w4`) — not by `agy` or `qwen` — and extendable via newline-separated paths in `AI_SANDBOX_DENY_EXTRA`. Relative paths or delimiter characters abort launch before executing the worker. Covers SSH/GPG/cloud/git/npm/Docker/Kube credentials, CLI OAuth stores, `~/.ai-runs` (Codex keeps its own `cwd` reachable in either mode—including a read-only checkout under `~/.ai-runs`—while denying sibling entries along `~/.ai-runs`; Claude workers allow only their own `--write` worktree and deny all of `~/.ai-runs` in read-only mode), `/tmp/tmux-{uid}`, `/run/user/{uid}`, and `.env*` files.

### 4.3. Codex native permissions (`share/codex-permissions.py`)

Generates a native `[permissions]` profile (`permissions.ai-task`) extending `:read-only` or `:workspace` without legacy `-s`/`sandbox_mode` flags (which override profile deny rules). Passes `--ignore-user-config`, `--ignore-rules`, `approval_policy="never"`, and marks project/workdir `trust_level="untrusted"`, forwarding only allowlisted model-selection keys (`model`, `model_reasoning_effort`, `model_verbosity`, `service_tier`) from `$CODEX_HOME/config.toml`. Expands `~/**/.env*` via a launch-time `os.walk` snapshot (depth <= 4, no symlinks, skipping common build/cache directories) and prunes redundant/non-existent parent paths for `bwrap` compatibility.

### 4.4. Headless Claude workers (`w1`–`w4`)

Both modes pass `--restricted`, `--safe-mode`, `--setting-sources ''`, empty strict MCP config, `--disable-slash-commands`, `--permission-prompts none`, `--disallowedTools 'Agent,Task,NotebookEdit'`, and `permissions.deny` `Read(...)` rules. Read-only restricts tools to `Read,Glob,Grep` in `plan` mode. `--write` enables `Edit,Write,Bash` in an isolated worktree with Claude's OS sandbox (`enabled=true`, `failIfUnavailable=true`, `allowUnsandboxedCommands=false`, `filesystem.denyRead`). On Linux, `sandbox.network.allowAllUnixSockets=true` works around seccomp `setgroups` failures, disabling Unix-socket seccomp filtering; live network egress and socket `denyRead` enforcement remain unverified.

### 4.5. `agy` and `qwen`

Run with `--mode plan` and `--approval-mode plan` respectively (plus `env -i`). Neither applies `share/sandbox-deny.txt` nor provides OS-level isolation; `--write` is rejected when `AI_SANDBOX=1`. `check_git()` provides detective (not preventive) change reporting via `git status --porcelain -uall`, `HEAD`, and dirty file object hashes.

### 4.6. Safe Git finalization and tmux hygiene

- **`safe_git()`** validates the worktree against `git worktree list --porcelain -z`, captures `trusted_gitdir` and a `stat`+content fingerprint of `$wt/.git` prior to worker launch, and executes post-worker Git commands with isolated config/attributes, disabled hooks/fsmonitor/filters/external diffs, and `--no-verify`. Tampered `$wt/.git` preserves the worktree as evidence and warns.
- **Anti-injection:** all generated script paths use `printf '%q'`; `prefix y` quotes prompt input with `"%%%"` and validates exact team membership; `ai-pane --clean` strips invalid UTF-8, C0/C1, and ESC sequences; `#` is stripped from `@label` to prevent `#[...]` tmux style injection; Python helpers always run isolated (`python3 -I`).

---

## 5. Installation and Verification

### Installation

`./install.sh` is idempotent: it symlinks regular files under `bin/` into `~/.local/bin/`, backs up pre-existing regular files to `<name>.pre-ai-tiers.<timestamp>`, and removes stale symlinks pointing into the repo. The checkout is live once linked. `tools/aix/` is built and installed separately with `cargo build --release` when desired.

### Verification Suites

All suites run without network access or live model calls:

- `shellcheck -S warning` across `bin/`, `share/config.sh`, `install.sh`, `scripts/check-public-tree.sh`, and `tests/*.sh`
- `python3 -m py_compile` plus `tests/test-codex-sandbox.py --unit-only`, `tests/test-config.py`, `tests/test-setup.py`, `tests/test-md-render.py`, `tests/test-theme-contrast.py`, `tests/test-pane-redraw.py`
- `tests/test-ai.sh`, `tests/test-team.sh` (includes `test-security.py` and `test-attention.py`), `tests/test-layout.sh`, `tests/test-presets.sh`, `tests/test-public-tree.sh`
- `(cd tools/aix && cargo test && cargo build)` and `python3 -I tests/test-audit.py`
- `scripts/check-public-tree.sh` (public-tree hygiene gate)

---

## 6. Key Design Decisions

- **Separate task ledger (`.tasks`):** logs contain arbitrary model output that may quote task markers; counters and `ai stats` read only `<agent>.tasks` written by `ai-task`.
- **Validated TOML config with shell-safe emission:** `share/config.py` validates strict schema before emitting quoted assignments; Bash never evaluates untrusted config syntax.
- **Sandbox on by default, opt-in integrations:** `sandbox = true`, `memory.enabled = false`, `AI_CLAUDE_WORKERS=0`, and no implicit personal script paths ensure safe out-of-the-box behavior on any machine.
- **Dedicated concurrency locks:** per-agent `<agent>.lock`, short `<agent>.tasks.lock`, non-blocking per-job `report.lock` in `ai-wait`, and `verdict.lock` in `ai-verdict` prevent race conditions without introducing a daemon.
- **Two binaries (`bin/ai` + optional `aix`), no daemon:** state lives in files (`$AI_RUN`) and SQLite WAL (`history.db`), keeping crash recovery transparent and inspectable.

---

## 7. Related Documentation

- [README.md](../README.md) — quickstart, requirements, permissions, and optional integrations
- [docs/CONFIG.md](CONFIG.md) — `config.toml` schema, environment variables, memory connector, and hooks
- [docs/TEAM_MODE.md](TEAM_MODE.md) — complete team workflow, layout presets, phases, and isolation limits
- [AGENTS.md](../AGENTS.md) — contributor and AI-agent rules

DETAIL Markdown uses `share/md-render.py` with colors supplied by `share/theme.sh`.
Headings omit markers; code uses muted text, and links retain their URLs.
Code fences close only with the same delimiter character and at least the opening length.
If Python fails, DETAIL falls back to plain wrapped text. `NO_COLOR` disables styling.
The solo launcher loads theme slots only for the interactive menu and does not paint a background.
Legacy aliases and custom skins use the same loader; unavailable palettes disable menu styling without changing child `NO_COLOR`.
Emerald inherits the terminal background.
Contrast checks use black for the inherited background; custom terminal backgrounds can change contrast.
Run `python3 -I tests/test-theme-contrast.py` to check normal text on all three skin surfaces.

## Local workflow verification

Run `scripts/ci-local.sh` with Docker and Python 3 installed on the host.
The runner derives commands and packages from `.github/workflows/verify.yml` and uses `ubuntu:26.04`.
It rejects workflow syntax outside its supported schema instead of ignoring execution settings.
It copies tracked, modified, ignored, and untracked files without changing the host tree.
Git metadata is excluded; the container creates an independent repository from the snapshot, including for Git worktrees.
The workflow runs shell suites as the non-root `ci` user. A failed step stops execution and prints its name and exit code.
Named volumes `ai-tiers-ci-apt` and `ai-tiers-ci-cargo` retain apt downloads and the Cargo registry between runs.
The first run requires network access, including Cargo dependency resolution because `tools/aix` has no committed lockfile.
Later runs reuse downloads but still update apt metadata and may contact package registries.
Remove these volumes to reset caches. Revert the runner and workflow additions to remove local verification support.
