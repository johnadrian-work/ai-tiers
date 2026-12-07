"""Validate user configuration and emit shell-safe Bash assignments."""
import os
from pathlib import Path
import shlex
import sys
import tomllib


WORKER_NAMES = ("claude", "codex", "agy", "qwen", "w1", "w2", "w3", "w4")


def config_dir():
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "ai-tiers"


def load():
    path = config_dir() / "config.toml"
    try:
        with path.open("rb") as source:
            data = tomllib.load(source)
    except FileNotFoundError:
        data = {}
    schema = {
        "sandbox": bool, "projects_root": str, "roles_dir": str, "env_file": str,
        "workers": list,
        "qwen": {"url": str, "model": str},
        "memory": {"enabled": bool, "command": str},
    }

    def validate(values, spec, prefix=""):
        for key, value in values.items():
            name = prefix + key
            if key not in spec:
                raise ValueError(f"unknown key: {name}")
            expected = spec[key]
            if isinstance(expected, dict):
                if type(value) is not dict:
                    raise ValueError(f"{name} must be a table")
                validate(value, expected, name + ".")
            elif type(value) is not expected:
                raise ValueError(f"{name} must be {expected.__name__}")
            elif isinstance(value, str) and "\0" in value:
                raise ValueError(f"{name} must not contain NUL")

    validate(data, schema)
    if "workers" in data and any(w not in WORKER_NAMES for w in data["workers"]):
        raise ValueError("workers must contain known worker names")
    if "AI_WORKERS" in os.environ and any(w not in WORKER_NAMES for w in os.environ["AI_WORKERS"].split()):
        raise ValueError("AI_WORKERS must contain known worker names")
    if "workers" in data and "AI_CLAUDE_WORKERS" not in os.environ:
        count = max((int(w[1:]) for w in data["workers"] if w.startswith("w")), default=0)
        print(f"export AI_CLAUDE_WORKERS={count}")
    # CULTERIO_ROOT is a deprecated fallback for older environments.
    fields = [
        ("AI_SANDBOX", data.get("sandbox"), "1"),
        ("AI_TIERS_PROJECTS_ROOT", os.environ.get("CULTERIO_ROOT") or data.get("projects_root"), str(Path.home())),
        ("AI_ENV_FILE", data.get("env_file"), ""),
        ("AI_WORKERS", " ".join(data["workers"]) if "workers" in data else None, "codex agy qwen w1 w2 w3 w4"),
        ("AI_ROLES_DIR", data.get("roles_dir"), ""),
        ("QWEN_LOCAL_URL", data.get("qwen", {}).get("url"), ""),
        ("QWEN_LOCAL_MODEL", data.get("qwen", {}).get("model"), "qwen-35b-agent"),
        ("AI_MEMORY_ENABLED", data.get("memory", {}).get("enabled"), "0"),
        ("AI_MEMORY_COMMAND", data.get("memory", {}).get("command"), ""),
    ]
    source = "environment" if "AI_SANDBOX" in os.environ else str(path) if "sandbox" in data else "default"
    print("AI_SANDBOX_SOURCE=" + shlex.quote(source))
    for key, value, default in fields:
        if type(value) is bool:
            value = "1" if value else "0"
        explicit = key in os.environ or value is not None
        value = os.environ.get(key, default if value is None else value)
        prefix = "export " if explicit else ""
        print(f"{prefix}{key}={shlex.quote(value)}")


if __name__ == "__main__":
    try:
        load()
    except (OSError, ValueError) as exc:
        print("ai-tiers: invalid config: " + " ".join(str(exc).splitlines()), file=sys.stderr)
        sys.exit(2)
