#!/usr/bin/env bash
# Scan all git-tracked filenames, symlink targets, and file contents for private/personal markers.
# Usage: scripts/check-public-tree.sh [--allowlist PATH] [REPO_DIR]
# Exit codes: 0 = clean, 1 = markers found, 2 = usage / repo / allowlist error.

set -euo pipefail

allowlist=""
explicit_allowlist=0
repo=""

while [ $# -gt 0 ]; do
  case "$1" in
    --allowlist)
      [ $# -ge 2 ] || { echo "check-public-tree: --allowlist requires a path" >&2; exit 2; }
      allowlist="$2"
      explicit_allowlist=1
      shift 2
      ;;
    -h|--help)
      echo "Usage: scripts/check-public-tree.sh [--allowlist PATH] [REPO_DIR]"
      exit 0
      ;;
    -*)
      echo "check-public-tree: unknown option: $1" >&2
      exit 2
      ;;
    *)
      [ -z "$repo" ] || { echo "check-public-tree: unexpected argument: $1" >&2; exit 2; }
      repo="$1"
      shift
      ;;
  esac
done

if [ -z "$repo" ]; then
  repo=$(git rev-parse --show-toplevel 2>/dev/null) || {
    echo "check-public-tree: not inside a git repository" >&2
    exit 2
  }
else
  repo=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || {
    echo "check-public-tree: not a git repository: $repo" >&2
    exit 2
  }
fi

if [ "$explicit_allowlist" -eq 0 ]; then
  allowlist="$repo/scripts/public-tree-allowlist.txt"
elif [ ! -f "$allowlist" ]; then
  echo "check-public-tree: allowlist not found: $allowlist" >&2
  exit 2
fi

exec python3 -I - "$repo" "$allowlist" "$explicit_allowlist" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys

repo = Path(sys.argv[1]).resolve()
allowlist_path = Path(sys.argv[2])
explicit_allowlist = sys.argv[3] == "1"

# Build marker patterns from fragments and code points so this script never matches itself.
p100 = "10" + "0"
p10 = "1" + "0"
p172 = "17" + "2"
octet = r"(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])"
cgnat_second = r"(?:6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])"
rfc1918_172_second = r"(?:1[6-9]|2[0-9]|3[01])"
p192 = "19" + "2"
p168 = "16" + "8"
private_terms = [
    "cul" + "terio",
    "cu" + "get",
    "po" + "arta",
    "va" + "tra",
]
home_prefix = "/" + "h" + "ome" + "/"
at = chr(64)
diacritic_chars = "".join(
    chr(cp)
    for cp in (
        0x0103, 0x0102,  # a-breve
        0x00E2, 0x00C2,  # a-circumflex
        0x00EE, 0x00CE,  # i-circumflex
        0x0219, 0x0218,  # s-comma
        0x021B, 0x021A,  # t-comma
        0x015F, 0x015E,  # s-cedilla (legacy)
        0x0163, 0x0162,  # t-cedilla (legacy)
    )
)

RULES = [
    ("tailscale-ip", re.compile(rf"(?<![0-9.]){p100}\.{cgnat_second}\.{octet}\.{octet}(?![0-9.])")),
    ("rfc1918-10", re.compile(rf"(?<![0-9.]){p10}\.{octet}\.{octet}\.{octet}(?![0-9.])")),
    ("rfc1918-172", re.compile(rf"(?<![0-9.]){p172}\.{rfc1918_172_second}\.{octet}\.{octet}(?![0-9.])")),
    ("rfc1918-192", re.compile(rf"(?<![0-9.]){p192}\.{p168}\.")),
    ("private-term", re.compile("|".join(private_terms), re.IGNORECASE)),
    ("home-path", re.compile(rf"(?<![A-Za-z0-9_-]){re.escape(home_prefix)}[A-Za-z0-9._-]+")),
    ("email", re.compile(rf"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+{at}[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{{2,}}(?![A-Za-z0-9.-])")),
    ("diacritics", re.compile("[" + re.escape(diacritic_chars) + "]")),
]

ASCII_RULES = [(name, pattern) for name, pattern in RULES if name != "diacritics"]

VALID_RULE_KEYS = (
    {name for name, _ in RULES}
    | {f"filename:{name}" for name, _ in RULES}
    | {f"symlink:{name}" for name, _ in RULES}
    | {"binary"}
)

PLACEHOLDER_DOMAINS = {
    "example.com",
    "example.org",
    "example.net",
    "example.edu",
    "localhost",
    "placeholder.com",
    "your-domain.com",
    "domain.com",
}
PLACEHOLDER_TLDS = (".example", ".invalid", ".test", ".localhost", ".local")
PLACEHOLDER_SUFFIXES = (".example.com", ".example.org", ".example.net", ".example.edu")


def is_placeholder_email(address: str) -> bool:
    domain = address.rsplit(at, 1)[-1].lower()
    if domain in PLACEHOLDER_DOMAINS:
        return True
    if domain.endswith(PLACEHOLDER_TLDS) or domain.endswith(PLACEHOLDER_SUFFIXES):
        return True
    return False


def load_allowlist(path: Path) -> set[tuple[str, str, str]]:
    allowed: set[tuple[str, str, str]] = set()
    if not path.exists():
        if explicit_allowlist:
            print(f"check-public-tree: allowlist not found: {path}", file=sys.stderr)
            sys.exit(2)
        return allowed
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = [part.strip() for part in line.split("|", 3)]
        if len(parts) != 4 or not all(parts):
            print(
                f"check-public-tree: invalid allowlist entry at {path}:{lineno} "
                f"(expected: <path> | <rule> | <exact token> | <reason>)",
                file=sys.stderr,
            )
            sys.exit(2)
        rel_path, rule_key, token, _reason = parts
        if any(ch in rel_path for ch in "*?["):
            print(
                f"check-public-tree: wildcards are not allowed in allowlist path at {path}:{lineno}: {rel_path}",
                file=sys.stderr,
            )
            sys.exit(2)
        if rule_key not in VALID_RULE_KEYS:
            print(
                f"check-public-tree: unknown allowlist rule at {path}:{lineno}: {rule_key}",
                file=sys.stderr,
            )
            sys.exit(2)
        allowed.add((rel_path, rule_key, token))
    return allowed


def scan_text(text: str, rules=RULES, rel="", prefix=""):
    hits = []
    for rule_name, pattern in rules:
        filtered = text
        for path, key, token in allow:
            if path == rel and key == prefix + rule_name:
                filtered = re.sub(r"(?<![A-Za-z0-9_])" + re.escape(token) +
                                  r"(?![A-Za-z0-9_])", "", filtered)
        for match in pattern.finditer(filtered):
            value = match.group(0)
            if rule_name == "email" and is_placeholder_email(value):
                continue
            hits.append((rule_name, value))
    return hits


allow = load_allowlist(allowlist_path)

proc = subprocess.run(
    ["git", "-C", str(repo), "ls-files", "-z"],
    capture_output=True,
    check=False,
)
if proc.returncode != 0:
    print(f"check-public-tree: git ls-files failed: {proc.stderr.decode(errors='replace').strip()}", file=sys.stderr)
    sys.exit(2)

tracked = [entry.decode("utf-8", errors="surrogateescape") for entry in proc.stdout.split(b"\x00") if entry]

findings = 0
for rel in tracked:
    for rule_name, value in scan_text(rel, rel=rel, prefix="filename:"):
        key = f"filename:{rule_name}"
        print(f"{rel}:0: [{key}] {value}")
        findings += 1

    full = repo / rel
    if full.is_symlink():
        target = os.readlink(os.fsencode(full)).decode("utf-8", errors="replace")
        for rule_name, value in scan_text(target, rel=rel, prefix="symlink:"):
            key = f"symlink:{rule_name}"
            print(f"{rel}:0: [{key}] {value}")
            findings += 1
        continue
    if not full.is_file():
        continue
    raw = full.read_bytes()
    if b"\x00" in raw:
        if (rel, "binary", "binary") not in allow:
            print(f"{rel}:0: [binary] binary file requires explicit allowlist entry")
            findings += 1
        ascii_text = raw.decode("ascii", errors="replace")
        for lineno, line in enumerate(ascii_text.split("\n"), 1):
            for rule_name, value in scan_text(line, ASCII_RULES, rel=rel):
                print(f"{rel}:{lineno}: [{rule_name}] {value}")
                findings += 1
        continue
    text = raw.decode("utf-8", errors="replace")
    for lineno, line in enumerate(text.splitlines(), 1):
        if full.resolve() == allowlist_path.resolve() and not line.lstrip().startswith("#"):
            columns = line.split("|", 3)
            if len(columns) == 4:
                columns[2] = ""
                line = "|".join(columns)
        for rule_name, value in scan_text(line, rel="" if full.resolve() == allowlist_path.resolve() else rel):
            print(f"{rel}:{lineno}: [{rule_name}] {value}")
            findings += 1

sys.exit(1 if findings else 0)
PY
