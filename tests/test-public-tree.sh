#!/usr/bin/env bash
# Regression tests for scripts/check-public-tree.sh.
# Injects each marker (constructed from fragments so this test stays clean) into
# temporary git repositories and verifies detection, clean passes, and allowlist rules.

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$REPO/scripts/check-public-tree.sh"

pass=0
fail=0
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

ok()   { pass=$((pass + 1)); printf '  PASS  %s\n' "$1"; }
bad()  { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1" >&2; }

new_repo() {
  local dir="$TMP_ROOT/$1"
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" config user.name "Test Runner"
  git -C "$dir" config user.email "runner@example.com"
  printf '%s\n' "$dir"
}

commit_all() {
  local dir="$1"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "fixture"
}

assert_pass() {
  local name="$1" dir="$2" out rc=0
  shift 2
  out=$("$CHECK" "$@" "$dir" 2>&1) || rc=$?
  if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
    ok "$name"
  else
    bad "$name (expected rc=0 empty output; got rc=$rc: $out)"
  fi
}

assert_fail_match() {
  local name="$1" dir="$2" expected="$3" out rc=0
  shift 3
  out=$("$CHECK" "$@" "$dir" 2>&1) || rc=$?
  if [ "$rc" -eq 1 ] && printf '%s\n' "$out" | grep -qF "$expected"; then
    ok "$name"
  else
    bad "$name (expected rc=1 containing '$expected'; got rc=$rc: $out)"
  fi
}

assert_error() {
  local name="$1" dir="$2" expected="$3" out rc=0
  shift 3
  out=$("$CHECK" "$@" "$dir" 2>&1) || rc=$?
  if [ "$rc" -eq 2 ] && printf '%s\n' "$out" | grep -qF "$expected"; then
    ok "$name"
  else
    bad "$name (expected rc=2 containing '$expected'; got rc=$rc: $out)"
  fi
}

# Build markers from fragments/code points so this file itself passes check-public-tree.sh.
ts_lo="10""0.6""4.0.1"
ts_mid="10""0.10""1.63.95"
ts_hi="10""0.12""7.255.254"
non_ts_lo="10""0.6""3.0.1"
non_ts_hi="10""0.12""8.0.1"
lan_ip="19""2.16""8.1.42"
rfc10_lo="1""0.0.0.1"
rfc10_hi="1""0.255.255.254"
rfc172_lo="17""2.16.0.1"
rfc172_mid="17""2.24.10.2"
rfc172_hi="17""2.31.255.254"
non_rfc172_lo="17""2.15.255.254"
non_rfc172_lo2="17""2.15.0.1"
non_rfc172_hi="17""2.32.0.1"
non_rfc172_hi2="17""2.32.255.254"
term_1="cul""terio"
term_2="cu""get"
term_3="po""arta"
term_4="va""tra"
home_real="/h""ome/alice/project"
home_placeholder="/h""ome/<user>/project"
email_real="alice""@""acme-corp.io"
email_placeholder="user@example.com"
ro_a_breve="$(python3 -I -c 'print(chr(0x0103))')"
ro_s_comma="$(python3 -I -c 'print(chr(0x0219))')"
ro_t_cedilla="$(python3 -I -c 'print(chr(0x0163))')"

# 1. Clean repository with safe placeholders, semver, and non-private IPs passes.
r=$(new_repo clean)
cat > "$r/README.md" <<EOF
# Clean repo
Public IP outside CGNAT: $non_ts_lo and $non_ts_hi
Public IPs outside RFC 1918 /12: $non_rfc172_lo, $non_rfc172_lo2, $non_rfc172_hi, $non_rfc172_hi2
Three-part version number: 10.0.1
Placeholder path: $home_placeholder
Placeholder contact: $email_placeholder
EOF
commit_all "$r"
assert_pass "clean repo passes (placeholders, semver, non-private IPs)" "$r"

# 2. Self-check: checker, allowlist template, and this test file pass without allowlisting.
r=$(new_repo self)
mkdir -p "$r/scripts" "$r/tests"
cp "$CHECK" "$r/scripts/check-public-tree.sh"
cp "$REPO/scripts/public-tree-allowlist.txt" "$r/scripts/public-tree-allowlist.txt"
cp "$REPO/tests/test-public-tree.sh" "$r/tests/test-public-tree.sh"
commit_all "$r"
assert_pass "checker, allowlist template, and test script match zero markers" "$r"

# 3. CGNAT IPs (bounds and midpoint).
for pair in "ts-lo:$ts_lo" "ts-mid:$ts_mid" "ts-hi:$ts_hi"; do
  label="${pair%%:*}"; val="${pair#*:}"
  r=$(new_repo "$label")
  printf 'line one\nendpoint = http://%s:8080\n' "$val" > "$r/config.txt"
  commit_all "$r"
  assert_fail_match "detects CGNAT ($label)" "$r" "config.txt:2: [tailscale-ip] $val"
done

# 4. RFC 1918 private LAN IPv4 ranges (10/8, 172.16/12 with boundaries, 192.168/16).
r=$(new_repo lan-192)
printf 'host=%s\n' "$lan_ip" > "$r/net.txt"
commit_all "$r"
assert_fail_match "detects RFC 1918 192.168/16 prefix" "$r" "net.txt:1: [rfc1918-192]"

for pair in "rfc10-lo:$rfc10_lo" "rfc10-hi:$rfc10_hi"; do
  label="${pair%%:*}"; val="${pair#*:}"
  r=$(new_repo "$label")
  printf 'host=%s\n' "$val" > "$r/net.txt"
  commit_all "$r"
  assert_fail_match "detects RFC 1918 10/8 ($label)" "$r" "net.txt:1: [rfc1918-10] $val"
done

for pair in "rfc172-lo:$rfc172_lo" "rfc172-mid:$rfc172_mid" "rfc172-hi:$rfc172_hi"; do
  label="${pair%%:*}"; val="${pair#*:}"
  r=$(new_repo "$label")
  printf 'host=%s\n' "$val" > "$r/net.txt"
  commit_all "$r"
  assert_fail_match "detects RFC 1918 172.16/12 ($label)" "$r" "net.txt:1: [rfc1918-172] $val"
done

r=$(new_repo rfc172-bounds)
printf 'lo1=%s\nlo2=%s\nhi1=%s\nhi2=%s\n' \
  "$non_rfc172_lo" "$non_rfc172_lo2" "$non_rfc172_hi" "$non_rfc172_hi2" > "$r/net.txt"
commit_all "$r"
assert_pass "RFC 1918 172.16/12 boundaries pass (172.15.x and 172.32.x)" "$r"

# 5. All four private service/brand strings (mixed case).
for pair in "t1:$term_1" "t2:${term_2^^}" "t3:$term_3" "t4:${term_4^^}"; do
  label="${pair%%:*}"; val="${pair#*:}"
  r=$(new_repo "$label")
  printf 'header\nsecond line\nref %s here\n' "$val" > "$r/notes.md"
  commit_all "$r"
  assert_fail_match "detects private term ($label)" "$r" "notes.md:3: [private-term]"
done

# 6. Absolute home directory with username.
r=$(new_repo home)
printf 'path=%s\n' "$home_real" > "$r/env.sh"
commit_all "$r"
assert_fail_match "detects absolute home path with username" "$r" "env.sh:1: [home-path]"

# 7. Non-placeholder email address.
r=$(new_repo email)
printf 'contact: %s\n' "$email_real" > "$r/AUTHORS.txt"
commit_all "$r"
assert_fail_match "detects non-placeholder email" "$r" "AUTHORS.txt:1: [email]"

# 8. Romanian diacritics (modern and legacy cedilla).
for pair in "a-breve:$ro_a_breve" "s-comma:$ro_s_comma" "t-cedilla:$ro_t_cedilla"; do
  label="${pair%%:*}"; val="${pair#*:}"
  r=$(new_repo "dia-$label")
  printf 'text with %s char\n' "$val" > "$r/doc.md"
  commit_all "$r"
  assert_fail_match "detects Romanian diacritic ($label)" "$r" "doc.md:1: [diacritics]"
done

# 9. Marker in git-tracked filename (both private term and diacritic).
r=$(new_repo fname-term)
printf 'clean content\n' > "$r/${term_3}.sh"
commit_all "$r"
assert_fail_match "detects private term in filename" "$r" "${term_3}.sh:0: [filename:private-term]"

r=$(new_repo fname-dia)
printf 'clean content\n' > "$r/file-${ro_s_comma}.txt"
commit_all "$r"
assert_fail_match "detects diacritic in filename" "$r" "file-${ro_s_comma}.txt:0: [filename:diacritics]"

# 10. Allowlist: justified entry passes; missing reason fails with rc=2; wildcard rejected.
r=$(new_repo allow-ok)
mkdir -p "$r/scripts"
printf 'contact: %s\n' "$email_real" > "$r/NOTICE.txt"
printf 'NOTICE.txt | email | %s | upstream copyright holder email\n' "$email_real" > "$r/scripts/public-tree-allowlist.txt"
commit_all "$r"
assert_pass "explicit allowlist entry with reason permits justified match" "$r"

printf '%s\n' "$term_1" >> "$r/NOTICE.txt"
assert_fail_match "new private term in allowlisted file fails" "$r" "NOTICE.txt:2: [private-term]"
printf 'NOTICE.txt | private-term | %s | compatibility\n' "$term_1" >> "$r/scripts/public-tree-allowlist.txt"
assert_pass "exact private token is exempt" "$r"
printf '%s\n' "$term_2" >> "$r/NOTICE.txt"
assert_fail_match "new term under same allowlisted rule fails" "$r" "NOTICE.txt:3: [private-term]"
printf 'contact: %s\n%s\n' "$email_real" "$term_1" > "$r/NOTICE.txt"
printf '%s_suffix\n' "$term_1" >> "$r/NOTICE.txt"
assert_fail_match "identifier suffix is not exempt" "$r" "NOTICE.txt:3: [private-term]"
printf 'contact: %s\n' "$email_real" > "$r/NOTICE.txt"
for location in reason comment; do
  printf 'NOTICE.txt | email | %s | upstream copyright holder email\n' "$email_real" > "$r/scripts/public-tree-allowlist.txt"
  if [ "$location" = reason ]; then
    printf 'NOTICE.txt | email | %s | %s\n' "$email_real" "$term_2" >> "$r/scripts/public-tree-allowlist.txt"
  else
    printf '# %s\n' "$term_3" >> "$r/scripts/public-tree-allowlist.txt"
  fi
  assert_fail_match "private term in allowlist $location fails" "$r" "scripts/public-tree-allowlist.txt:2: [private-term]"
done

r=$(new_repo allow-bad)
mkdir -p "$r/scripts"
printf 'clean\n' > "$r/README.md"
printf 'README.md | email | token |\n' > "$r/scripts/public-tree-allowlist.txt"
commit_all "$r"
assert_error "allowlist entry without reason fails with rc=2" "$r" "invalid allowlist entry"

r=$(new_repo allow-glob)
mkdir -p "$r/scripts"
printf 'clean\n' > "$r/README.md"
printf 'docs/* | email | token | too broad\n' > "$r/scripts/public-tree-allowlist.txt"
commit_all "$r"
assert_error "allowlist wildcard path fails with rc=2" "$r" "wildcards are not allowed"

# 11. Tracked symlinks: scan target text via readlink without following the target.
r=$(new_repo sym-home)
ln -s "$home_real" "$r/link.txt"
commit_all "$r"
assert_fail_match "detects marker in tracked symlink target (dangling)" "$r" "link.txt:0: [symlink:home-path]"

r=$(new_repo sym-term)
ln -s "../${term_1}/config" "$r/svc-link"
commit_all "$r"
assert_fail_match "detects private term in tracked symlink target" "$r" "svc-link:0: [symlink:private-term]"

r=$(new_repo sym-allow)
mkdir -p "$r/scripts"
ln -s "$home_real" "$r/link.txt"
printf 'link.txt | symlink:home-path | %s | fixture symlink target\n' "${home_real%/project}" > "$r/scripts/public-tree-allowlist.txt"
commit_all "$r"
assert_pass "allowlist permits justified symlink target marker" "$r"

r=$(new_repo sym-nofollow)
printf 'secret %s %s\n' "$term_1" "$home_real" > "$TMP_ROOT/outside-secret.txt"
ln -s "../outside-secret.txt" "$r/ref.txt"
commit_all "$r"
assert_pass "tracked symlink with clean target is not followed" "$r"

# 12. Binary files and NUL bytes: require explicit allowlist and still scan ASCII markers.
r=$(new_repo bin-unlisted)
printf '\000\001\002binary\000' > "$r/image.bin"
commit_all "$r"
assert_fail_match "unallowlisted binary file fails with [binary]" "$r" "image.bin:0: [binary]"

r=$(new_repo bin-allow)
mkdir -p "$r/scripts"
printf '\000\001\002binary\000' > "$r/image.bin"
printf 'image.bin | binary | binary | reviewed fixture asset\n' > "$r/scripts/public-tree-allowlist.txt"
commit_all "$r"
assert_pass "allowlisted clean binary file passes" "$r"

r=$(new_repo bin-nul-bypass)
printf '\000header\npath=%s\n' "$home_real" > "$r/payload.dat"
commit_all "$r"
assert_fail_match "NUL byte does not hide ASCII marker in unallowlisted file" "$r" "payload.dat:2: [home-path]"

r=$(new_repo bin-allow-with-marker)
mkdir -p "$r/scripts"
printf '\000\001metadata %s %s\000\n' "$term_2" "$rfc10_lo" > "$r/asset.bin"
printf 'asset.bin | binary | binary | reviewed fixture asset\n' > "$r/scripts/public-tree-allowlist.txt"
commit_all "$r"
assert_fail_match "allowlisted binary still fails on embedded ASCII marker" "$r" "asset.bin:1: [private-term]"

r=$(new_repo bin-late-nul)
python3 -I - "$r/late.dat" "$rfc172_lo" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"a" * 9000 + b"\n" + b"\x00" + sys.argv[2].encode("ascii") + b"\n")
PY
commit_all "$r"
assert_fail_match "NUL byte after 8192 bytes still detects marker" "$r" "late.dat:2: [rfc1918-172]"

printf '\ntest-public-tree: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
