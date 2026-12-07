#!/usr/bin/env python3
"""Generate ai-task Codex CLI config overrides (one TOML assignment per line)."""
import json
import os
import sys
import tomllib

with open(sys.argv[1], encoding="utf-8") as source:
    lines = source.read().splitlines()
# Root-wide globs are unsupported by Codex. Expand the shared recursive
# dotenv rule below, after collecting directory denies, to avoid mount overlaps.
scan_dotenv = any(line.strip() == "~/**/.env*" for line in lines)
lines = [line for line in lines if not (line.strip().startswith("/") and
         any(char in line for char in "*?[")) and "**" not in line]
project_dotenv = os.path.join(os.path.realpath(os.environ["AI_PROJECT"]), ".env*")
work_dotenv = os.path.join(os.path.realpath(sys.argv[3]), ".env*")
lines += [project_dotenv, work_dotenv]
# Deny sibling runs and metadata, but keep this worker's cwd reachable in either mode.
# Read-only tasks may themselves inspect a checkout under ~/.ai-runs.
own = os.path.realpath(sys.argv[3])
base = os.path.realpath(os.path.expanduser("~/.ai-runs"))
if os.path.commonpath([base, own]) == base and own != base:
    lines = [line for line in lines if line.strip() != "~/.ai-runs"]
    current = base
    for part in os.path.relpath(own, base).split(os.sep):
        lines += [os.path.join(current, entry) for entry in os.listdir(current) if entry != part]
        current = os.path.join(current, part)
else:
    lines.append(base)
lines += os.environ.get("AI_SANDBOX_DENY_EXTRA", "").splitlines()
lines.append(os.path.realpath(os.environ.get("CODEX_HOME", os.path.expanduser("~/.codex"))))
paths = []
for line in lines:
    path = line.strip().replace("{uid}", str(os.getuid()))
    if not path or path.startswith("#"):
        continue
    if not path.startswith(("~/", "/")):
        raise ValueError("sandbox deny paths must be absolute or start with ~/")
    if any(char in path for char in "()\r\n"):
        raise ValueError("sandbox deny path contains permission-rule delimiters")
    if path not in paths:
        paths.append(path)
# Apply the same Codex-only restrictions to extra rules, too.
paths = [path for path in paths if "**" not in path and not
         (path.startswith("/") and any(char in path for char in "*?[") and
          path not in (project_dotenv, work_dotenv))]
# bwrap cannot bind a missing child when its parent is missing as well.
# Such paths contain no existing secret; retain missing leaves with real parents.
paths = [path for path in paths if any(c in path for c in "*?[") or
         os.path.lexists(os.path.expanduser(path)) or
         os.path.isdir(os.path.dirname(os.path.expanduser(path)))]
if scan_dotenv:
    home = os.path.expanduser("~")
    denied_dirs = {os.path.normpath(os.path.expanduser(path)) for path in paths
                   if not any(c in path for c in "*?[")}
    skip_dirs = {".git", "node_modules", ".venv", "venv", "target",
                 "__pycache__", ".cache", ".npm", ".cargo", ".rustup"}
    # Snapshot only: new files and dotenv files deeper than four directories
    # below HOME are not covered. Do not follow directory symlinks.
    for root, dirs, files in os.walk(home, followlinks=False):
        depth = len(os.path.relpath(root, home).split(os.sep)) if root != home else 0
        dirs[:] = [name for name in dirs if depth < 4 and name not in skip_dirs
                   and os.path.normpath(os.path.join(root, name)) not in denied_dirs]
        paths.extend(os.path.join(root, name) for name in files
                     if name.startswith(".env"))
# A child deny under an existing deny is redundant and can make bwrap fail.
expanded_paths = [os.path.expanduser(path) for path in paths]
parents = [path for path in expanded_paths if not any(c in path for c in "*?[")]
paths = [path for path in paths if not any(
    os.path.expanduser(path).startswith(parent.rstrip(os.sep) + os.sep)
    for parent in parents if parent != os.path.expanduser(path))]
# Native Codex permission profiles; JSON string escaping is valid TOML basic strings.
quote = lambda value: json.dumps(value, ensure_ascii=False)
filesystem = {os.path.expanduser(path): "none" for path in paths}
filesystem[os.path.realpath(sys.argv[3])] = "write" if sys.argv[2] == "1" else "read"
# Exact broad denies must never be overridden merely to make cwd readable.
for path in paths:
    expanded = os.path.expanduser(path)
    if not any(char in expanded for char in "*?[") and os.path.commonpath([os.path.realpath(expanded), os.path.realpath(sys.argv[3])]) == os.path.realpath(expanded):
        raise ValueError("workdir is inside a denied path: " + expanded)
entries = [quote(path) + "=" + quote(access) for path, access in filesystem.items()]
print('permissions.ai-task={extends=' + quote(":workspace" if sys.argv[2] == "1" else ":read-only") + ',filesystem={' + ','.join(entries) + '}}')
# Project config is untrusted input too; CLI trust entries disable project layers.
for root in {os.path.realpath(os.environ["AI_PROJECT"]), os.path.realpath(sys.argv[3])}:
    print("projects." + quote(root) + '.trust_level="untrusted"')
# Ignore user sandbox/hooks/MCP config, retain only model selection and generation settings.
config = os.path.join(os.environ.get("CODEX_HOME", os.path.expanduser("~/.codex")), "config.toml")
try:
    with open(config, "rb") as source:
        settings = tomllib.load(source)
except FileNotFoundError:
    settings = {}
for key in ("model", "model_reasoning_effort", "model_verbosity", "service_tier"):
    if key in settings:
        if not isinstance(settings[key], str):
            raise ValueError("invalid Codex model setting: " + key)
        print(key + "=" + quote(settings[key]))
