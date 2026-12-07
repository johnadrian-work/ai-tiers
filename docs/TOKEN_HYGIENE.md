# Token Hygiene — `aix tokens` + `ai tokens`

> Added v0.12.0 (2026-05-31). Goal: **know what you burn**, not build a billing system.

## TL;DR

```bash
ai tokens          # per-project T1 Claude  +  global all-CLI (ccusage)
aix tokens -p      # per-project T1 Claude only (fast, no network)
aix tokens --days 7 --json   # machine-readable, 7d window
```

## The two consumption axes

The launcher measures consumption on **two different axes** — don't conflate them:

| Axis | Tiers | Source | Tool |
|---|---|---|---|
| **$ cost** | T3/T5/T7 (OpenRouter) | `balance` start/end diff per session | `aix balance`, session-end summary |
| **tokens** | T1 Claude (native) | `~/.claude/projects/*/*.jsonl` `usage` blocks | `aix tokens` |
| **tokens (global)** | all CLIs | each CLI's local store | `ai tokens` → `ccusage` |

T1 Claude is a **flat Pro Max subscription**: tokens are real but `$` marginal is ~0. So for T1, "tokens" = *usage hygiene / awareness*, not a bill. For OpenRouter tiers, the `$` diff is the bill and was already tracked.

## Why `output`, not the big number

A Claude Code `usage` block has four counters:

```json
{"input_tokens":6,"output_tokens":23,
 "cache_creation_input_tokens":29882,"cache_read_input_tokens":16037}
```

`aix tokens`:

- ranks projects by **`output`** (the genuine "work produced" signal),
- surfaces `cache_r` but labels it `($0 on Pro Max)`.

## Tokens in the flow (exit summary)

You don't need to remember `ai tokens`. When a **T1 claude** session ends — `ai` → `c` → work → exit — the session summary prints the tokens for *that* session:

```
▸ session ended
  tier      T1 · claude
  duration  1h24m
  tokens    out 1.2M · in 18K · cache_r 340M ($0)   ← here
  cwd       /path/to/project
```

Best-effort: the launcher recorded `started_at` + `cwd`; at exit `tokens::session_summary_line` opens the `.claude` project folder for that cwd and sums transcript lines with ISO `timestamp ≥ started_at`. **Caveat**: two concurrent `ai claude` in the *same* directory merge into one number (Claude Code keys sessions by a UUID the launcher never sees). One-claude-per-dir is exact. Only T1 emits this line (other tiers have no `.claude` transcript; cloud tiers already show `$` cost).

## Architecture

- **`tools/aix/src/tokens.rs`** — walks `~/.claude/projects/`, mtime-gates by `--days`, parses each `*.jsonl` line containing `"usage"` (`message.usage` or top-level `usage`), aggregates per project. Project label = the folder slug (cwd with `/`→`-`) with the `$HOME` prefix stripped (`-tmp-user-ai-tiers` → `ai-tiers`; `~` for `$HOME` itself; aix 0.13.1 — it used to be the last dash-separated piece). No new crate deps.
- **`bin/ai` → `tokens)` case** — runs `aix tokens --by-project`, then `npx -y ccusage@latest` for the global all-CLI view. Graceful if `npx` missing.

## Scope & deferred

- **Native reader = T1 Claude only** (proven, rich data).
- **opencode (T3/T5/T7) + Ollama (T4)** → covered by the `ccusage` global half. Native parsing **deferred**: the current opencode build exposes only `storage/session_diff` locally; locate the message/token store before claiming native support.
- **Per-session DB join** (token columns on the `sessions` table) **deferred**: matching a transcript to one `ai` launch by cwd+time is fuzzy; wrong attribution is worse than none. `--by-project` already gives correct attribution from the transcript folder.

## Field survey (why we didn't reinvent)

Generic tools count tokens **per-CLI globally**; none attribute to *our* tier/project — that's the only slice we built.

- [ccusage](https://github.com/ryoppippi/ccusage) — de-facto standard, `.claude` JSONL → daily/session tables. **Adopted** for the global view.
- [tokscale](https://github.com/junhoyeo/tokscale) — Rust TUI, multi-CLI (opencode + claude + kimi + gemini + codex).
- [toktrack](https://github.com/mag123c/toktrack), [tokentelemetry](https://github.com/VasiHemanth/tokentelemetry) — alternatives.
