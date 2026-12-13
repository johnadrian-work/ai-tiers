# Worker profiles — starting point for the “auto” role

The profile is an initial hypothesis. When `ai stats` has n ≥ 5 verified claims
for an agent on the current project, measured history overrides this profile.

## codex — OpenAI Codex
- Strengths: precise code reading, bugs, edge cases, diff review; runs read-only
  commands requested in the prompt (searches, existing tests, `git log`) to verify claims.
- Weaknesses: broad web research; sometimes overconfident in one hypothesis.
- Good roles: review, verification, debugging a specific file or function.

## agy — Google Antigravity
- Strengths: large context, library documentation and versions, architecture summaries,
  second opinions on plans.
- Weaknesses: less precise line-level claims than codex; request file:line evidence.
- Good roles: research, code mapping, second-opinion.

## qwen — local Qwen server ($0; endpoint must be reachable)
- Strengths: inexpensive volume — lists, summaries, repeated mechanical checks.
- Weaknesses: long reasoning and subtle code; makes the most mistakes of these three.
- Good roles: sorting/triage, format checks, mechanical edits with clear instructions.
- Not for review or verification: precision 47% (n=58 claims, `ai stats` 2026-12-13).

## Delegation rules
- Give every task a concrete goal, named files, and expected output.
- Use two different agents for two perspectives on risky problems (auth, data, production).
- The orchestrator plans, delegates, requests review, and integrates; it does not write code or explore the repository itself.
- Analysis/review is read-only for everyone. Implementation uses `ai-task --write <agent>` in an isolated worktree for any worker in free mode; with `AI_SANDBOX=1`, only codex and Claude workers can write.
- Another worker checks each worker’s claims and patches; the orchestrator personally checks conflicts and medium/high risks.

<!-- claude-workers:start -->
## Claude workers

Workers are independent of the orchestrator, each with a panel, lock, ledger, and session.
Maximum 4, default 0; enable with `AI_CLAUDE_WORKERS=N` (1..4). Every task requires a model:
haiku for mechanical work, sonnet for implementation and review, opus for subtle code,
architecture, and difficult debugging. Start with the cheapest capable model;
upgrade only after a rejected review. Workers can implement in worktrees with `--write`
or analyze read-only as instructed. They inherit user configuration; managed policies
may still apply. See sandbox limits in TEAM_MODE.
<!-- claude-workers:end -->

## Specialties and worker selection

The orchestrator is the PM and team lead: it plans, delegates, and integrates.
For each task, choose the specialty (`--role`), agent, and Claude worker model.
Any available worker can receive any specialty; agent and task permissions still apply.

| Role | When | Recommended agent/model |
|---|---|---|
| `ux` | Flows, states, accessibility, UI text; inspected mockup | w1..wN / sonnet |
| `frontend` | Existing components and tokens | w1..wN / sonnet; codex for tests |
| `backend` | APIs, data, reversible migrations | w1..wN / sonnet; opus for subtle code; codex for tests |
| `tests` | Normal, edge, failure cases; regression before fix | codex |
| `marketing` | Positioning, messaging, product page | w1..wN / sonnet; agy for web research |
| `docs` | Documentation and verified commands | w1..wN / sonnet; qwen for mechanical work only |
| `security` | Auth, secrets, input, exposure; second opinion | codex + another independent worker, w1..wN / opus |

Workers run sandboxed by default (`AI_SANDBOX=1`). Set `sandbox = false` or `AI_SANDBOX=0` for free mode (skills, MCP, browser).
The orchestrator can request a named skill from a worker.
