# Changelog

## 0.49.0 — 2026-12-17

- Add isolated Docker verification from workflow steps with apt and Cargo caches and runner regression tests.

- Show a reattach summary only for unseen answers, failures, or plan changes while away.
- Count every appended task completion using detach cursors, including session switches.
- Use `u` in the summary to jump DETAIL to the next unseen worker.
- Restart crashed Claude with `r` in the same run and recover from durable team state.
- Run exit connectors only when the session closes, never during a restart.
- Require tmux 3.3 or later before creating a team session.
- Rollback: restore version 0.48.0 to remove summaries and restart support; saved run ledgers remain compatible.

## 0.48.0 — 2026-12-17

- Keep previous, current, and next PLAN steps visible, with state colors and accurate remaining counts.
- Preserve worker state glyphs beside selection markers; show idle phases as a dash and failed phases with a cross.
- Color DETAIL phase chips and format durations in minutes and seconds without stranding a final chip.
- Persist orchestrator crashes as failed and show the exit code, saved run, running workers, and close action.
- Make focus fill the window with CLAUDE; use `prefix t` to restore the side panes.
- Synchronize focus with native zoom, preserve other pane zooms, and reveal TEAM and DETAIL after focused crashes.
- Keep the current PLAN step visible in one row and allow nine-row layouts.
- Use singular worker counts and reset crash message styling; preserve `NO_COLOR`.
- Reflow panes after resizing focused CLAUDE and using native unzoom; remove the redundant initial focused layout call.
- Reset terminal styling after the crash close prompt and isolate git-guard fixtures from watchdog logs.
- Align contributor Python checks with CI and run pane-content checks in both CI workflows. Wait for complete frames instead of a fixed capture delay.
- Rollback: revert the 0.48.0 patch. Existing run files require no migration.

## 0.47.0 — 2026-12-17

- Render DETAIL Markdown with theme colors, readable headings, muted code, bullets, and preserved link URLs.
- Raise emerald and cobalt hint contrast, soften cobalt and brass body ink, and preserve the default terminal background.
- Use shared theme slots in the solo launcher and honor `NO_COLOR`.
- Preserve legacy and custom skin colors without changing child `NO_COLOR`; tolerate missing themes and completed Markdown files.
- Preserve tabs, single-line code spans, and code inside emphasis and links in DETAIL; match fenced code delimiters by character and length.
- Add luminance and contrast checks, renderer regressions, and four-skin render captures.
- Correct the DETAIL renderer documentation and add Markdown renderer and theme contrast checks to Forgejo CI.
- Rollback: revert the 0.47.0 patch. Run files and pane layouts do not change.

## 0.46.1 — 2026-12-13

- Remove qwen from review and verification: the orchestrator prompt names codex, agy, or a Claude worker as reviewers, and the qwen profile lists review as unsuitable (precision 47%, n=58 claims).
- qwen keeps triage, format checks, and mechanical edits.
- Rollback: revert the 0.46.1 patch. No run files change.

## 0.46.0 — 2026-12-12

- Show PLAN completion counts, pending steps, a progress bar, and a persisted current-step timer.
- Format DETAIL NOW events as timestamped readable actions with shortened paths and cell-aware truncation.
- Harden PLAN redraws, concurrent timers, and path redaction; use available DETAIL height for recent actions.
- Use theme colours for PLAN progress and NOW timestamps, verbs, and objects; honour `NO_COLOR`.
- Recognize actions after quoted working directories even when Agy omits the command separator.
- Preserve commands after directory wrappers and share wrapper stripping between PHASE and NOW.
- Redact bare user homes and paths attached to short flags without consuming shell delimiters.
- Retain complete worker output in the raw log files.
- Rollback: revert the 0.46.0 patch and remove `.plan-timing.json` from affected run directories if desired. Existing run files require no migration.

## 0.45.1 — 2026-12-12

- Explain system package installation in root containers without sudo and expected doctor failure when AI tools are missing.
- Clarify that team mode requires authenticated workers only for delegated tasks and supports Claude Code solo sessions.
- Rollback: revert the 0.45.1 documentation and help patch; no runtime behavior or data formats change.

## 0.45.0 — 2026-12-12

- Add numbered first-run instructions, account requirements, minimum setup, and recovery actions.
- Print installer prerequisites and next steps without downloading packages.
- Require explicit Claude authentication and a Codex auth file plus successful login status in doctor.
- Enable only installed worker CLIs during non-interactive initialization.
- Handle team help without configuration side effects and reject invalid directories before prompts.
- Label the Claude menu probe as installed rather than authenticated.
- Rollback: revert the 0.45.0 patch; this restores permissive auth diagnostics and previous onboarding defaults. No data migration is required.

## 0.44.3 — 2026-12-12

- Explain the launcher tiers and human-led team workflow at the top of the README.
- Add reviewed screenshots, labeled design concepts, a demo recording, and a lightweight animated preview.
- Allowlist the exact media paths for the public-tree hygiene check.
- Rollback: revert the 0.44.3 documentation and media patch; no runtime behavior or data formats change.

## 0.44.2 — 2026-12-08

- Redraw DETAIL when task snapshot fields, prompts, or final answers change; acknowledge only numeric tasks.
- Publish completion log footers before status.
- Add a deterministic redraw race regression, separate CI shell suites, and preserve Git repository diagnostics.
- Rollback: revert the 0.44.2 patch; this restores the redraw race. No data migration is required.

## 0.44.1 — 2026-12-07

- Preserve PLAN and ROSTER resize invalidation during rendering, and retry failed ROSTER frames.
- Preserve DETAIL redraw invalidation when zoom or resize arrives during an in-flight frame.
- Share bounded tmux assertion polling with preset tests, including zoom checks and pane dumps on timeout.
- Poll layout assertions until the renderer and client status line are ready, with bounded waits and captured-pane timeout diagnostics.
- Correct the README clone URL.
- Trust the checkout directory in GitHub and Forgejo CI, and guard Git installation and trust ordering with regression checks.
- Rollback: revert the 0.44.1 patch; no data migration is required.

## 0.44.0 — 2026-12-07

- Generalize the memory API configuration, retaining deprecated environment fallbacks.
- Sanitize the public tree and enforce hygiene checks in Forgejo and GitHub CI.
- Remove private documentation and untrack local task notes.
- Rollback: revert the 0.44.0 patch; no data migration is required.

## 0.43.0 — 2026-12-07

- Make ai-tiers English-only: translate CLI output, worker and orchestrator prompts, profiles, roles, and neutral theme names; retain Romanian role and theme aliases and readers for legacy verdicts, interrupted tasks, and conclusion files. Summarize Claude and Codex authentication without exposing account identifiers. Use `AI_TIERS_PROJECTS_ROOT` with a deprecated legacy root variable fallback. Includes README quickstart, LICENSE (MIT), AGENTS.md and the public-tree hygiene check.
- Finish migration review fixes: document sandbox defaults and isolated writes, accept English team shortcuts, preserve configured project roots with empty legacy overrides, and keep capture output opt-in at an explicit path. Add Codex login privacy and empty-root regressions; match whole worker identifiers in prompt checks to avoid temporary-path collisions.
- Rollback: revert the 0.43.0 patch; legacy run readers preserve compatibility.

## [0.42.0] — 2026-12-07

- Remove personal endpoints and optional integration defaults from the public core.
- Enable worker sandbox mode by default and report its source.
- Add Python-based `ai doctor`, safe `ai init`, and `ai team` entry points.
- Return failing doctor status codes and make attention fixtures independent of inherited layout.
- Reject symlinked init paths, unsupported doctor URLs and unknown workers; validate optional login and memory API configuration.
- Load team env_file before dispatch and cover clean-home defaults with regression tests.
- Rollback: revert this patch; no user configuration is overwritten.

## [0.41.0] — 2026-12-07

### Changed
- Add validated TOML configuration, environment overrides, and extra role directories.
- Add bounded team-finished and verdict-recorded hooks. Memory persistence now requires explicit opt-in.
- Preserve sandbox and launcher Qwen fallbacks. Self-improve is now opt-in; the verdict-recorded hook replaces the implicit adapter.
- Preserve explicit AI_SELF_IMPROVE and AI_SELF_IMPROVE_TIMEOUT across existing tmux servers.

### Tests
- Add isolated configuration and connector regression tests to CI.

### Rollback
- Revert the 0.41.0 patch. No data migration is required.

Earlier history is not part of the public repository.
