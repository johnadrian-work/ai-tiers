# AIX Guide

`aix` provides session history, local tasks, token usage, and an optional remote memory API.
It does not launch agents.

## Local commands

- `aix history list|show|resume` inspects launcher history.
- `aix todo add|list|done|clear` manages local tasks.
- `aix status --json` lists sessions; `aix focus` recommends a terminal.
- `aix tokens --by-project --days 7` reads local Claude transcripts.
- `aix project --path /path/to/project` shows project context.
- `aix balance` reads the configured OpenRouter balance.
- `aix doctor` checks dependencies, the database, and optional memory connectivity.

History and tasks use `~/.local/share/ai-tiers/history.db`.
Run `aix --help` or `aix <command> --help` for flags.

## Memory API configuration

Set `AI_MEMORY_API_URL` to your API base URL and `AI_MEMORY_API_KEY` to its secret key.
There is no default endpoint or key. Legacy variable names remain supported for existing installations.
A nonempty primary variable takes precedence; an empty primary uses the fallback.
Set `AIX_DEVICE` to override the hostname used as a source tag.

```bash
export AI_MEMORY_API_URL=https://memory.example.com
# Supply AI_MEMORY_API_KEY through your environment or configured env_file.
aix search "release procedure" --project example
aix remember "The release procedure requires a passing full verification suite." --project example
aix recent --limit 5 --project example
aix note add "Review the release checklist" --project example --pin
aix note list
aix note done 1
```

The API must implement GET `/health`, `/memory/recent`, and `/notes/list`.
It must implement POST `/memory/search`, `/memory/add`, `/notes/add`, `/notes/resolve`, and `/sprint/notify`.
Memory reads and search send the key in `X-API-Key`; other POST requests include `api_key` in the JSON body.
Memory writes require at least 40 characters and importance of at least 4.
HTTP failures produce errors. Remote commands use live requests without a local cache.
`aix watch <pid> --notify` sends process transitions through `/sprint/notify`.
The request and response structures are defined in `tools/aix/src/memory_api.rs`
and `tools/aix/src/search.rs`; this is an API contract, not support for arbitrary memory servers.
