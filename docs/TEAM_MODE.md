# Team Mode (`ai team`) — Workflow, Layout, Isolation, and Operations

> Version: 0.47.0 · Source of truth: `bin/` and `share/`. If this guide and the code disagree, the code wins.

## 1. Overview

Team mode launches a `tmux` workspace where **Claude Code** acts as the orchestrator (plans work, assigns tasks to headless worker CLIs, cross-checks claims and patches, records verdicts, and writes a conclusion) while you monitor progress and approve integration.

Workers available in the shared registry (`share/agents.tsv`):

- `codex` — OpenAI Codex CLI
- `agy` — Google Antigravity CLI
- `qwen` — Qwen Code CLI (requires `[qwen] url` in `config.toml`; disabled until configured)
- `w1`–`w4` — headless Claude workers (disabled by default; enable via `workers` in `config.toml` or `AI_CLAUDE_WORKERS=1..4`)

## 2. Screen Layout and Presets

```text
┌─ BRIEF · full width ───────────────────────────────────────────────┐
│ word-wrapped brief (up to 3 rows; prefix b opens full text)        │
├─ PLAN · 2/5 ───────────────────────────────────────────────────────┤
│ ✓ previous · ● current ← now                                       │
├─ CLAUDE · orchestrator ────────┬─ TEAM ────────────────────────────┤
│ plans, dispatches, verifies    │ ACT NOW when attention is needed  │
│                                │ AGENT STATE PHASE TASK … VERDICT  │
│                                ├─ DETAIL ──────────────────────────┤
│                                │ task · phases · NOW · result      │
└────────────────────────────────┴───────────────────────────────────┘
```

Select the layout preset with `AI_LAYOUT=plan-top|classic|focus` (default: `plan-top`; invalid values print a warning and fall back to `classic`). The active preset is recorded in `team.env`.

- **`plan-top` (default):** full-width `BRIEF` above full-width `PLAN`; `CLAUDE` on the left, `TEAM` and `DETAIL` stacked on the right.
- **`classic`:** `CLAUDE` on the left; `TEAM`, `DETAIL`, `PLAN`, and `BRIEF` stacked on the right.
- **`focus`:** zooms `CLAUDE` to the full window width. Worker states remain in the status bar; `prefix t` restores the side panes.

Native `prefix z` unzoom also exits focus; the next `prefix t` focuses CLAUDE immediately. Zooming another pane remains intact. A focused orchestrator crash reveals TEAM and DETAIL before the close prompt.

At window heights below 35 rows, `BRIEF` shrinks to 1 row and `PLAN` to 3 rows (down to 1 row when needed to keep every pane visible); otherwise `BRIEF` uses up to 3 rows and `PLAN` up to 4. `BRIEF` wraps at word boundaries using Unicode display-cell widths and truncates overflow with `…`. Resizing while a pane is zoomed preserves zoom and defers layout recomputation via `layout.pending` until unzoom.

### Live status, phases, and unseen tracking

- **Orchestrator status (`bin/ai-claude-state`):** injected into the team session only via `claude --settings <run>/hooks.json`. Displays `● working`, `? needs you` (with terminal `BEL`), `! approve`, or `✗ failed` on the pane border, in `ACT NOW`, and first in the status bar. `PreToolUse` on `Bash` records observable orchestrator phases (`plan`, `dispatch`, `wait`, `verdict`, `integrate`, `waiting`) in `claude.phase` for the `CLAUDE` pane label.
- **Worker phases (`share/phases.py`):** a single watcher (`share/phases.py watch`), started by `ai-task` under the agent lock, polls the agent log (50 ms resolution) and writes `<agent>.phases` JSONL entries (`task`, `writable`, `time`, `phase`, `action`).
  - Phase progression: `queued → reading → searching → analyzing → editing → testing → answer → seen` (`editing` appears only on `--write` tasks).
  - `TEAM` shows `PHASE` at width >= 79 columns, `ROLE` at >= 66, and `MODEL` at >= 86; below 79 columns, `STATE` shows the active phase for running workers.
  - `DETAIL` shows the phase strip with observed durations, recent `NOW` actions, and Markdown output rendered by `share/md-render.py` with theme colors, plus recorded verdicts. It falls back to plain wrapped text if Python or `share/md-render.py` fails. With a nonempty `NO_COLOR`, it prints plain text.
- **Unseen results and attention jump:** completed or failed tasks stay marked `new answer` / `failed · not seen` in `TEAM` (and `N unseen` in the status bar) until `DETAIL` displays them while the session is attached, the window is active, and no other pane is zoomed. Acknowledgment is written atomically to `<agent>.<task>.seen`.
  - `prefix u` cycles focus through unseen `failed` → unseen `done` → `stalled` in team order.
  - `prefix y` prompts for an agent name to pin in `DETAIL` (empty Enter returns to auto-follow, which holds each active agent for at least 5 seconds to prevent flicker).
- **Status bar (`ai-pane --bar`):** refreshes every 2 seconds via `<run>/bar.sh`. Shows items requiring attention first (`failed`, `stalled`, `claude ?/!/✗`), followed by working/queued counts, `plan N/M`, task/verdict totals, elapsed minutes, and key hints. Narrow terminals drop trailing metadata first, never the attention section.

### Keybindings inside a team session

`prefix` is your configured `tmux` prefix (default `Ctrl-b`).

| Key | Action |
|---|---|
| `prefix y` | Pin a worker in `DETAIL` (empty Enter = auto-follow) |
| `prefix u` | Jump to the next worker needing attention |
| `prefix b` | Open the full sanitized brief in a popup (`less -R` or `cat`) |
| `prefix t` | Toggle `focus` layout (restores prior geometry on second press) |
| `prefix g` | Open `lazygit` (or `git status`) popup in the current pane directory |
| `prefix e` | Open a shell popup in the current pane directory |
| `prefix z` | Native `tmux` pane zoom / unzoom |
| `prefix d` | Detach (`tmux attach -t ai-<project>-<HHMMSS>` to reattach) |

Outside team windows, `prefix b` and `prefix t` keep their prior bindings. Typing `/exit` in the `CLAUDE` pane ends the run and closes the `tmux` session. If Claude exits with a non-zero exit code, the panes stay open until you press Enter so you can inspect the error and worker output.

## 3. End-to-End Workflow

1. Run `ai team [dir]` (or bare `ai` → pick a project → select team mode).
2. **Select workers:** available workers are pre-checked `[x]`; unavailable ones appear as `[-]` with the reason (not installed, missing login, or Qwen endpoint not configured / unreachable). If zero workers are selected, `ai-team` falls back to launching `claude` solo.
3. **Choose roles:** `[a]uto` (default; Claude chooses roles from the brief, `share/agents.md`, and `ai stats` history) or `[m]anual` (select from `share/roles/NN-<slug>.md` plus any overrides/additions from `roles_dir` in `config.toml`; in `fzf`, Enter selects, `Alt-Enter` uses your typed text, Esc = `auto`).
4. **Sandbox mode:** displays the active sandbox setting and its source (`environment`, `config.toml`, or `default`). When neither `config.toml` nor `AI_SANDBOX` sets it on an interactive TTY, the wizard prompts `[s]andbox (default) / [f]ree`.
5. **Enter brief:** typed via readline (`read -e`) with optional inclusion of `todos.md` from the project root.
6. **Orchestration:** Claude writes `plan.md`, dispatches tasks with `ai-task`, waits on detached tasks with `ai-wait`, and asks a different worker to verify claims and patches.
7. **Verdicts:** Claude records every verified claim with `ai-verdict <agent> <task#> <verdict> "<claim>" "<how>"` (the verdict tokens are `confirmed|rejected|partial`; see `bin/ai-verdict --help`).
8. **Conclusion and approval:** Claude writes `conclusion.md`, summarizes findings and patches, and asks before integrating via `git apply --3way <patch>` or `git merge --squash <branch>` and running tests.
9. **Exit hooks and connectors:** on Claude exit, `share/connectors.py` runs the optional `[memory]` connector (if enabled in `config.toml`) and the optional `~/.config/ai-tiers/hooks/team-finished` executable, without altering the orchestrator exit status.

## 4. Task Dispatch, Background Jobs, and Worktrees

### `ai-task`

```text
ai-task [--write] [--bg] [--continue] [--role ROLE] [--model haiku|sonnet|opus] AGENT "PROMPT"
```

- The prompt must be a **single quoted argument**; extra arguments fail with exit code `2`.
- Per-agent `flock` on `$AI_RUN/<agent>.lock` serializes tasks for the same worker while different workers run in parallel. Waiting beyond `AI_QUEUE_MAX_WAIT` (default `1800` seconds) records `failed` with reason `queue-timeout` in `<agent>.tasks` and exits with code `75`.
- `--role ROLE` attaches instructions from matching `share/roles/NN-<slug>.md` (or `roles_dir`) and persists `<agent>.role` for subsequent tasks.
- `--continue` resumes the worker's previous session ID stored in `<agent>.session` (`codex exec resume`, `agy --conversation`, `qwen --resume`, `claude --resume`). Cannot be combined with `--write`.
- `--model haiku|sonnet|opus` is **required** for headless Claude workers `w1`–`w4` and rejected for all other workers.
- **Stall detection:** if `<agent>.log` does not grow for `AI_STALL_SECS` (default `90`), the watchdog marks `<agent>.status` as `stalled` (`!` in `TEAM` and the status bar). Growth returns it to `running`.
- **Quota detection:** if a worker exits non-zero and the last 25 output lines match explicit HTTP 429 / quota / rate-limit patterns, the ledger records outcome `quota` (tracked separately in `ai stats`; `timeout` and `interrupted` take precedence).

### Detached tasks (`--bg`) and `ai-wait`

- `ai-task --bg ...` creates `$AI_RUN/jobs/<agent>.<id>/`, starts a detached supervisor (`share/ai-background.py`), and returns immediately.
- The supervisor tracks the owning `tmux` server PID and session ID every second; after 3 consecutive failures or `HUP`/`TERM`/`INT`, it escalates `SIGHUP` → 5s → `SIGTERM` → 2s → `SIGKILL` over the worker session. Detaching (`prefix d`) leaves tasks running.
- `ai-wait any|all [--checkin SEC] [agent...]` (default check-in `180` seconds, all agents in `team.env`) snapshots unreported jobs and consumes each result at most once via non-blocking `report.lock`.
  - Exit codes: `0` result reported (including worker failure), `3` check-in reached with no result yet, `1` nothing pending/unreported, `2` invalid arguments or result read error.

### Isolated writes (`--write`)

- Requires a Git repository and `$AI_RUN` outside the repository. For another Git repository, use `AI_PROJECT=<path> ai-task --write ...`.
- Creates an ephemeral Git worktree `$AI_RUN/wt/<agent>-<N>` from `HEAD` on branch `ai/<run>/<agent>-<N>`. Uncommitted working-tree changes are **not** included (a warning is emitted if dirty).
- On completion, `ai-task` finalizes changes using `safe_git` (explicit `--git-dir` and `--work-tree`, `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, disabled filter drivers and external diffs), writes `$AI_RUN/patches/<agent>-<N>.diff` via `git diff --cached --binary HEAD`, commits onto the branch, and removes the worktree.
- If `$wt/.git` was tampered with during execution, `ai-task` extracts the patch through the pre-recorded gitdir, emits a warning, and keeps the worktree for inspection.
- In sandbox mode (`AI_SANDBOX=1`), `--write` is permitted only for `codex` and headless Claude workers `w1`–`w4`; `agy` and `qwen` are rejected with exit code `2`. In free mode (`AI_SANDBOX=0`), any worker can use `--write`.

## 5. Sandbox and Security Model

Sandbox mode is **on by default** (`sandbox = true` in `~/.config/ai-tiers/config.toml` / `AI_SANDBOX=1`). It applies to team **workers**; the orchestrator (`claude`, launched by `bin/ai-team`) keeps its normal Claude Code user permissions, environment, and configuration, with `--add-dir <run>` and pre-approved `Bash(ai-task:*)`, `Bash(ai-wait:*)`, and `Bash(ai-verdict:*)`. See [docs/CONFIG.md](CONFIG.md) for how to switch to free mode (`sandbox = false` or `AI_SANDBOX=0`).

### Shared defenses (`AI_SANDBOX=1`)

- **Clean environment (`env -i`):** workers inherit only `HOME`, `PATH`, `LANG`, `LC_ALL`, `TERM`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR` (when set), plus `AI_TASK_MARK` for orphan cleanup. `codex` also receives `CODEX_HOME` if set; `qwen` receives generated `OPENAI_BASE_URL`, `OPENAI_API_KEY=local`, and `OPENAI_MODEL`. `TMUX`, `SSH_AUTH_SOCK`, `DBUS_SESSION_BUS_ADDRESS`, `AI_RUN`, `AI_PROJECT`, and API keys are stripped.
- **Shared secret deny list (`share/sandbox-deny.txt`):** consumed only by Codex and headless Claude workers (`w1`–`w4`) — **not** by `agy` or `qwen` — and extendable with newline-separated paths in `AI_SANDBOX_DENY_EXTRA`. Covers SSH keys, Git/Gitea tokens, `.netrc`, AWS/gcloud/gh/kube/Docker/npm credentials, GnuPG, keyrings, CLI OAuth stores, `.env*`, `/tmp/tmux-{uid}`, `/run/user/{uid}`, and `~/.ai-runs` (Codex keeps its own `cwd` reachable in both read-only and `--write` modes while denying sibling entries along `~/.ai-runs`; Claude workers allow only their own `--write` worktree and deny all of `~/.ai-runs` in read-only mode). Missing list or invalid syntax fails closed.

### Per-worker isolation matrix (`AI_SANDBOX=1`)

| Worker | Read-only mechanism | `--write` mechanism | Known limits |
|---|---|---|---|
| `codex` | Native `[permissions]` profile `permissions.ai-task` extending `:read-only` via `share/codex-permissions.py`; `--ignore-user-config`, `--ignore-rules`, project marked `untrusted`, `approval_policy="never"` | Same profile extending `:workspace` in isolated worktree; `$CODEX_HOME` denied to tools | `.env*` scan under `$HOME` is a launch-time snapshot (max depth 4, no symlinks, skips build/cache dirs); files created after launch or deeper than 4 levels are not covered. Do not rely on complete network or concurrent-run isolation. |
| `w1`–`w4` (Claude) | `--restricted`, `--safe-mode`, `--setting-sources ''`, empty strict MCP, `--disable-slash-commands`, `--permission-mode plan`, `--tools Read,Glob,Grep`, `permissions.deny` `Read(...)` rules | `--permission-mode acceptEdits`, `--tools Read,Glob,Grep,Edit,Write,Bash`, Claude OS sandbox (`enabled=true`, `failIfUnavailable=true`, `allowUnsandboxedCommands=false`, `filesystem.denyRead`) in isolated worktree | Not a container (`/tmp` remains writable). On Linux/Ubuntu, `sandbox.network.allowAllUnixSockets=true` works around `apply-seccomp` errors, disabling the seccomp Unix-socket filter. Live network egress isolation and glob/`denyRead` enforcement on local sockets are unverified — do not promise network isolation. |
| `agy` | `--mode plan` (CLI flag + `env -i` only) | Rejected (`rc=2`) | **No deny-list (`share/sandbox-deny.txt`) and no OS-level isolation.** Plan mode is a CLI flag, not a security boundary. Git guard only reports working-tree changes after execution; it cannot prevent or revert writes. |
| `qwen` | `--approval-mode plan` (CLI flag + `env -i` only) | Rejected (`rc=2`) | **No deny-list (`share/sandbox-deny.txt`) and no OS-level isolation.** Same caveats as `agy`. |

**Cross-worker handoff in sandbox mode:** `~/.ai-runs` is denied to sandboxed Codex and Claude workers with narrow per-path exceptions. Codex (`share/codex-permissions.py`) keeps the worker's own `cwd` reachable in either mode (`read` in read-only mode—including a read-only checkout located under `~/.ai-runs`—and `write` for `--write` worktrees), denying sibling runs and run metadata enumerated along `~/.ai-runs` at launch. Headless Claude workers (`w1`–`w4`) allow only their own `--write` worktree and deny all of `~/.ai-runs` in read-only mode. Because `$AI_RUN/patches/` remains denied to another sandboxed reviewer, copy patches to a temporary directory outside `~/.ai-runs` (for example under `/tmp`) when dispatching a sandboxed review.

### Free mode (`AI_SANDBOX=0`)

Free mode passes the user's inherited environment (with internal `AI_*` variables removed except `AI_TASK_MARK`), enables user configs, MCPs, skills, and browser tools, runs Codex with `--dangerously-bypass-approvals-and-sandbox`, Claude workers with `--permission-mode bypassPermissions`, `agy` with auto/bypass, and `qwen` with yolo. Read-only behavior is prompt-only. `--write` still uses isolated Git worktrees and `safe_git` patch extraction.

## 6. Roles, Verdicts, and `ai stats`

- **Bundled roles (`share/roles/NN-<slug>.md`):** line 1 is the menu label; line 3 onward is prepended to the worker's first task. Custom roles can be added or overridden via `roles_dir` in `config.toml` (matching basenames replace bundled files).
- **Task ledger (`<agent>.tasks`):** written exclusively by `ai-task` (`N\tstart|done|failed|timeout|interrupted|quota\tHH:MM:SS[\tmodel|queue-timeout]`). Logs are never parsed for counts.
- **Verdicts (`verdicts.jsonl`):** written by `ai-verdict` under `verdict.lock` with deduplication on `(agent, task, verdict, claim)`.
- **Accuracy (`ai stats [project]`):** computes `(confirmed + 0.5 * partial) / n` per worker and per Claude `worker/model`. Counts below `n = 5` are flagged as small sample size. Historical project stats are injected into `orchestrator.md` on the next run.
- **Honest limit:** verdicts measure whether a claim held up under verification recorded by the orchestrator, not absolute ground truth. Each verdict stores `how` so you can audit the evidence.

## 7. Run Directory Contract (`~/.ai-runs/<project>/<timestamp>/`)

| Path | Writer | Purpose |
|---|---|---|
| `brief.md` | `ai-team` | User brief (+ optional `todos.md`) |
| `team.env` | `ai-team` | Initial `agent=role`, `AI_LAYOUT`, and `AI_SANDBOX`; `mtime` provides run start time |
| `orchestrator.md` / `.sh` | `ai-team` | System prompt and launcher script for Claude |
| `hooks.json` | `ai-team` | Claude Code hook wiring for `ai-claude-state` |
| `claude.status` / `.phase` / `.pane` | `ai-team`, `ai-claude-state` | Orchestrator status, observable phase, and tmux pane ID |
| `detach.json` / `detach.lock` | `session-state.py` | Detach snapshot with ledger cursors and its session lock |
| `away-summary.txt` / `away-popup` | `session-state.py` | Reattach summary and active popup marker |
| `claude.error` | `ai-claude-state`, crash screen | Last failure message, cleared on restart |
| `claude.restarts` | Crash screen | Number of fresh orchestrator restarts in this run |
| `.plan-timing.json` | PLAN pane | First observed start epoch per active checklist line; redraws and pane restarts retain elapsed time. Completed or replaced lines are removed. |
| `plan.md` | Orchestrator (`claude`) | Checklist rendered by `PLAN` (`- [ ]`, `- [~]`, `- [x]`) |
| `conclusion.md` | Orchestrator (`claude`) | Final synthesis; up to 20 KB passed to optional memory connector on exit |
| `<agent>.log` | `ai-team`, `ai-task`, `ai-verdict` | Full task and verdict log (never used for counts) |
| `<agent>.tasks` / `.tasks.lock` | `ai-task` | Authoritative TSV task ledger and sequence lock |
| `<agent>.status` / `.lock` | `ai-team`, `ai-task` | `idle`, `running`, `stalled`, `done`, `failed` and per-agent `flock` |
| `<agent>.cur` / `.prompt` / `.last.md` | `ai-task`, `ai-agy-stream` | Active task metadata, prompt text, and last final response |
| `<agent>.phases` | `share/phases.py watch` | JSONL phase and action timeline for `DETAIL` and `TEAM` |
| `<agent>.role` | `ai-task --role` | Orchestrator-assigned role overriding `team.env` |
| `<agent>.session` | `ai-task`, `ai-agy-stream` | Session / conversation ID for `--continue` |
| `<agent>.<task>.seen` | `ai-pane --detail` | Visual acknowledgment marker for unseen tracking |
| `patches/<agent>-<N>.diff` | `ai-task --write` | Binary-safe Git diff from isolated worktree |
| `wt/<agent>-<N>/` | `ai-task --write` | Ephemeral worktree (removed after clean finalization) |
| `jobs/<agent>.<id>/` | `ai-background.py`, `ai-task`, `ai-wait` | Detached job state (`submitted`, `started`, `n`, `result`, `rc`, `errors`, `reported`, `report.lock`, `supervisor.log`) |
| `verdicts.jsonl` / `verdict.lock` | `ai-verdict` | Structured verdicts and concurrency lock |
| `brief-view.sh`, `brief-popup.sh`, `layout.sh`, `layout.lock`, `layout.pending`, `focus.sh`, `bar.sh` | `ai-team` | Generated tmux helper scripts and resize locks |

## 8. Robustness and Known Limits

- **Timeouts and orphan cleanup:** `ai-task` runs workers under `timeout -k 10 $AI_TASK_TIMEOUT` (default `900` s), validates real elapsed time via `EPOCHREALTIME` (distinguishing true timeouts from instant OOM/KILL), and kills surviving process groups plus `/proc/*/environ` matches carrying `AI_TASK_MARK`. Simultaneous `SIGKILL` of both `ai-task` and its supervisor/watchdog, or processes that strip `AI_TASK_MARK`, cannot guarantee cleanup.
- **Minimum `tmux` version:** `tmux >= 3.3` is required (`display-popup`, `pane-border-lines`).
- **Pre-existing `tmux` server environment:** `tmux new-session` inherits the running `tmux` server's environment for new panes unless explicitly propagated (`ai-team` explicitly propagates `AI_THEME`, `AI_LAYOUT`, and configured `orchestrator.sh` variables).
- **Multi-line paste in brief prompt:** `read -r -e` captures only the first line on multi-line paste; place long briefs in `todos.md` or pass a single line.
- **Unseen / verdict atomicity:** `verdicts.jsonl` and `<agent>.log` are appended sequentially under `verdict.lock` (not a cross-file transaction). In `ai-wait`, a crash between writing `result` to stdout and touching `reported` can repeat delivery once.
- **Testing:** run `tests/test-team.sh`, `tests/test-layout.sh`, `tests/test-presets.sh`, `python3 -I tests/test-pane-content.py`, `python3 -I tests/test-config.py`, `python3 -I tests/test-setup.py`, `python3 -I tests/test-md-render.py`, `python3 -I tests/test-theme-contrast.py`, `python3 -I tests/test-pane-redraw.py`, and `python3 -I tests/test-codex-sandbox.py --unit-only`. All suites use local stubs (no network, no API cost).

### Help and invalid paths

`ai team --help` and `ai team -h` print usage and exit successfully without loading user configuration or starting a session.
`ai-team` validates the project directory before probing workers or prompting for input.
Missing paths and regular files fail immediately with a non-zero exit status.

The PLAN border shows `done/total`, the current step elapsed time, and remaining steps (`total - done`). Previous, current, and next steps occupy separate body rows. Completed rows use the success color, the current row uses bold ink, and upcoming rows use the hint color. Its progress bar uses the working colour for completed steps and the hint colour for remaining steps; empty plans show `0/0`. Timing starts when PLAN first observes `[~]`, not when the file was written.

DETAIL shows up to eight recent NOW actions, newest last, within the available height. Empty thinking events are omitted. PHASE and NOW share directory-wrapper stripping before command classification. Leading `cd <dir> &&` and `cd <dir>;` wrappers preserve the following command, including unspaced separators and quoted directories glued directly to the command. Fallbacks with `||` and dangling separators remain visible. Task prompts use the same path shortening.

DETAIL NOW rows use `HH:MM:SS  verb  object` with muted timestamps, working-colour verbs, and ink-colour objects. `NO_COLOR` disables these colours and PLAN bar colours. Actions include read, search, edit, run, think, and write. Paths inside `AI_PROJECT` are relative; home paths use `~`, including bare `~user` and paths attached to short flags. Shell delimiters remain visible. Long rows are truncated by terminal cells. The worker `.log` files retain complete output; raw-log access is unchanged. If no timing ledger exists, log-derived actions use the log modification time.

DETAIL phase chips use success, working, hint, and failure colors with matching glyphs. Durations use minutes and seconds above one minute. Idle workers show `—`; failed workers mark their last observed phase with `✗`. Selection uses a separate `▸` column.

If Claude exits with a nonzero code, the run and pane become failed. The crash message shows the exit code, saved run directory, and running worker count. Inspect worker output before pressing Enter to close the session.

### Away summaries and crash recovery (0.49.0)

Team sessions require tmux 3.3 or later. Session-scoped `client-detached`,
`client-attached`, and `client-session-changed` hooks track the last client leaving.
Other clients can continue watching without creating an away interval.
An indexed global `client-session-changed[7949]` fallback also handles switches
into ordinary sessions, because tmux runs this hook in the destination context.
It preserves other hook indices and operates only on registered team runs.

The first reattach shows a summary only when an unseen answer, a failure, or a plan
change occurred while away. An unchanged session stays silent regardless of elapsed time.
Each appended task outcome is counted, including several completions from one worker.
Press bare `u` inside the popup to jump DETAIL to the next unseen item.
Any other key dismisses the popup. Existing prefix bindings remain unchanged.
Small windows receive a status message instead. A visible crash screen takes precedence.

The ephemeral `detach.json` stores the detach time, plan snapshot, and byte cursors
for each task ledger. Reattach consumes it. `away-summary.txt` stores popup text;
`detach.lock` serializes hook events. `away-popup` prevents DETAIL from acknowledging
answers while the summary covers the screen. Existing run file formats remain unchanged.

After a Claude crash, the session preserves its failed status and exposes helper panes.
The screen shows the last error, saved run directory, and live helper count.
Press `r` to start Claude fresh in the same run with the original flags.
The recovery prompt directs Claude to `plan.md`, `verdicts.jsonl`, and unreported
jobs through `ai-wait`. It does not use `--resume`.
`claude.error` stores the last failure message; `claude.restarts` counts requested restarts.
Another crash returns to the same recovery screen. Other keys leave it open.
Press Enter to close the session. Exit connectors run once on Enter or a successful
Claude exit, and never on `r`. Saved run files remain available after closing.
