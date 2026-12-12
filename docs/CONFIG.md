# Configuration and connectors

Python 3.11 or newer is required. The commands read `${XDG_CONFIG_HOME:-~/.config}/ai-tiers/config.toml`.
A missing file is allowed. Invalid TOML, unknown keys, and incorrect types stop the command with one error line.
Bash evaluates only shell-quoted assignments from the validator. It never evaluates TOML source.

Explicit environment variables take precedence over configuration. Configuration takes precedence over built-in defaults.
An explicitly empty environment variable also takes precedence.
Built-in defaults are shell-local; only environment and TOML values are exported to child processes.

| TOML key | Type | Environment variable | Default |
| --- | --- | --- | --- |
| `sandbox` | boolean | `AI_SANDBOX` | `true` (`1`) |
| `projects_root` | string | `AI_TIERS_PROJECTS_ROOT` | Home directory |
| `env_file` | string | `AI_ENV_FILE` | No file loaded |
| `workers` | array of strings | `AI_WORKERS` (space-separated) | codex, agy, qwen, w1–w4 |
| `roles_dir` | string | `AI_ROLES_DIR` | No extra directory |
| `qwen.url` | string | `QWEN_LOCAL_URL` | Not configured |
| `qwen.model` | string | `QWEN_LOCAL_MODEL` | `qwen-35b-agent` |
| `memory.enabled` | boolean | `AI_MEMORY_ENABLED` | `false` (`0`) |
| `memory.command` | string | `AI_MEMORY_COMMAND` | Empty |

Boolean environment variables use `0` and `1`. Existing sandbox validation still applies.
The team wizard displays the sandbox mode and its source. Qwen is unavailable until `[qwen] url` is configured.

Extra roles replace bundled files with the same basename. Other files add roles.
Use the bundled `NN-slug.md` convention: the first line contains the label; instructions start on line three.

## Example

This example contains no personal paths or endpoints:

```toml
sandbox = true
# projects_root = "/path/to/projects"
# roles_dir = "/path/to/extra-roles"

[qwen]
url = "http://localhost:8080/v1"
model = "qwen-35b-agent"

[memory]
enabled = false
# command = "aix remember"
```

## Memory connector

Enable memory and set `command` to persist a nonempty `conclusion.md` after the orchestrator exits.
The command is split with POSIX shell quoting rules. No shell expansion, pipelines, or redirects are performed.
The executable must exist on `PATH`, or be an executable path.
The connector appends these arguments:

```text
-p PROJECT -t team,ai-tiers -i 6 CONTENT
```

`CONTENT` contains the existing team header and up to 20,000 bytes from the conclusion.
The connector has a 20-second timeout. Missing commands, failures, and timeouts produce one warning.
Memory is disabled by default, including when `aix` is installed.

## Hooks

Place executable files under `${XDG_CONFIG_HOME:-~/.config}/ai-tiers/hooks/`.
Hooks run directly, without a shell wrapper. Include an interpreter line such as `#!/bin/sh`.
Each hook has a 20-second timeout. Timed-out process groups are killed.
Output is suppressed. A failure produces at most one warning. Missing or nonexecutable hooks are silently skipped.
Hook failures never change the main command's exit code.

| Hook | Positional arguments |
| --- | --- |
| `team-finished` | `RUN_DIR PROJECT_NAME` |
| `verdict-recorded` | `RUN_DIR PROJECT_NAME AGENT TASK VERDICT CLAIM HOW` |

Both hooks receive `AI_RUN` and `AI_PROJECT_NAME` in their environment, plus the inherited command environment.
Verdict hooks also receive `AI_VERDICT_AGENT`, `AI_VERDICT_TASK`, `AI_VERDICT`, `AI_VERDICT_CLAIM`, and `AI_VERDICT_HOW`.
`AI_PROJECT`, when present, is the project directory; it is distinct from the project name.

`team-finished` runs after the memory attempt, even if memory is disabled or fails.
It runs before team pane cleanup. Solo sessions have no team-finished event.
`verdict-recorded` runs after a verdict is persisted, for all verdict types. Duplicate verdicts do not invoke it again.

## Legacy self-improve compatibility

Self-improve is opt-in and disabled by default. The `verdict-recorded` hook replaces the implicit adapter.
Set `AI_SELF_IMPROVE` to the Python script path to retain the legacy self-improve adapter.
`AI_SELF_IMPROVE=off` disables that adapter. `AI_SELF_IMPROVE_TIMEOUT` retains its existing behavior.
Both variables are propagated to the orchestrator even when the tmux server already exists.
The adapter records only `rejected` and `partial` verdicts. There is no implicit personal script path.
A verdict hook runs independently of the legacy adapter. Avoid enabling both for the same destination.

## Rollback

Revert the 0.42.0 patch to restore the previous launcher. Configuration and hooks do not modify repository data.

Sandbox is on by default. It blocks worker network access, MCP, browser access, and writes outside permitted paths where CLI/OS isolation is supported. Antigravity (agy) and Qwen have no OS-level isolation equivalent to Codex; their plan modes are not a security boundary. Set `sandbox = false` in `~/.config/ai-tiers/config.toml` to use free mode. `AI_SANDBOX=0` overrides the file for one invocation.

Run `ai init` for a commented configuration template. Use `--non-interactive` to enable only installed `codex`, `agy`, and `qwen` CLIs, or an empty worker list. Existing files are never overwritten.
Run `ai doctor` to check dependencies and enabled workers. Use `--json` for machine-readable results.
Run `ai team [dir]` to start a team in the specified directory.

`env_file` is optional. The launcher and `tswitch` source it as shell code and export its variables. Use a trusted file.

Deprecated compatibility fallbacks: `CULTERIO_ROOT` for `AI_TIERS_PROJECTS_ROOT`, Romanian verdict tokens and `concluzie.md` for legacy runs, and `poarta`/`vatra`/`v7` theme aliases for `emerald`/`cobalt`/`brass`.

### AIX memory API

Set `AI_MEMORY_API_URL` and `AI_MEMORY_API_KEY` for the optional AIX memory backend.
There is no default URL or key. Each nonempty value overrides its deprecated environment fallback.
An empty value uses the fallback. See [AIX Guide](AIX_GUIDE.md) for the HTTP contract.

### First-run configuration

Run `ai init` to choose workers interactively. The command never overwrites an existing configuration.
For a minimum team, enable `w1` to reuse the required Claude Code installation and login.
`ai init --non-interactive` enables only installed `codex`, `agy`, and `qwen` CLIs, or an empty list.
Installation does not confirm authentication or local endpoint readiness. Run `ai doctor` and resolve each failure.
Doctor requires a non-empty Codex auth file and a successful `codex login status`; an environment API key alone is insufficient.
Claude authentication must explicitly report `loggedIn: true`.
The launcher's Claude `installed` label checks only whether its CLI is on PATH.
