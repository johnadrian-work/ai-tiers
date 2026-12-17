#!/bin/bash
# Regression tests for team mode (ai-task, ai-verdict, ai-stats).
# Stub agents only — no network, no cost. Run: tests/test-team.sh
# Each case is a repro found by a real team run (see CHANGELOG 0.19.0 / 0.20.0).

set -uo pipefail
export AI_SANDBOX=1
export QWEN_LOCAL_URL=http://localhost:8080/v1
export AI_SELF_IMPROVE=off  # Never touch the real observation store.
unset TMUX TMUX_PANE  # Stub suite is independent of the invoking tmux server.
REPO="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)" && [ -d "$T" ] || { echo "mktemp failed" >&2; exit 1; }
# Literal cmdline matching; never interpret temporary paths as regular expressions.
owned_pids() {
  python3 - "$1" <<'PYPROC'
import os
from pathlib import Path
import sys
needle = sys.argv[1].encode()
excluded = set()
pid = os.getpid()
while pid > 0:
    excluded.add(pid)
    try:
        pid = int(Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[1])
    except (OSError, ValueError, IndexError):
        break
for entry in Path("/proc").iterdir():
    if not entry.name.isdigit() or int(entry.name) in excluded:
        continue
    try:
        command = (entry / "cmdline").read_bytes().replace(b"\0", b" ")
        if needle in command:
            print(entry.name)
    except OSError:
        pass
PYPROC
}
cleanup() {
  local pid
  while read -r pid; do
    [ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null || :
  done < <(owned_pids "$T/")
  rm -rf "$T"
}
trap cleanup EXIT
mkdir -p "$T/sleep-bin" "$T/bin" "$T/runs/proj"
ln -s "$(command -v sleep)" "$T/sleep-bin/sleep"
AI_TEST_SLEEP="$T/sleep-bin/sleep"
# agy speaks stream-json (what ai-task asks for since 0.22): init with conversation_id, steps, result
cat > "$T/bin/agy" <<'EOF'
#!/bin/bash
AI_TEST_SLEEP="$(cd "$(dirname "$0")/.." && pwd)/sleep-bin/sleep"
emit() {  # <text> → the three events agy prints in print mode with --output-format stream-json
  printf '{"event":"init","conversation_id":"570b24ea-f749-4425-95dd-324af9a6ca7f","init":{}}\n'
  printf '{"event":"step_update","step_update":{"conversation_id":"570b24ea-f749-4425-95dd-324af9a6ca7f","step_index":0,"state":"DONE","step_type":"user_input"}}\n'
  printf '{"event":"result","result":{"status":"SUCCESS","response":%s}}\n' "$(printf '%s' "$1" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')"
}
case "$*" in
  *ESCALATE*) trap '' TERM HUP; echo $$ > "@TEST_PID@"; "$AI_TEST_SLEEP" 120 & wait ;;
  *WATCH*) "$AI_TEST_SLEEP" 2
           # stderr reaches the task log without stream-parser buffering.
           for _ in {1..20}; do echo activity >&2; "$AI_TEST_SLEEP" 0.2; done
           emit "watch ok" ;;
  *GITCOMMIT*) printf 'rogue\n' >> base.txt; git add base.txt; git commit -qm rogue; emit "commit ok" ;;
  *GITNEW*) touch untracked/new; emit "new ok" ;;
  *PROJECT_SCOPE*) emit "$PWD" ;;
  *GITTOUCH*) touch changed; rm -f removed; emit "git ok" ;;
  *BGLONG*) "$AI_TEST_SLEEP" 2; emit "bg long" ;;
  *SLEEP*) "$AI_TEST_SLEEP" 5.137; emit late ;;
  *EMPTY*) emit "" ;;
  *MIMIC*) emit $'ok\n━━━ TASK #9 · 00:00 ━━━\n✗ TASK #9 failed (timeout 1s)\n' ;;
  *SLOW*)  "$AI_TEST_SLEEP" 2; emit "slow ok" ;;
  *HOLDPIPE*) setsid "$AI_TEST_SLEEP" 3.137 & emit "holding the pipe" ;;   # grandchild keeps stdout (the filter pipe) open
  *ORPHAN*) setsid "$AI_TEST_SLEEP" 4 & emit "ok orphan" ;;   # grandchild that escapes the worker group
  *STUBBORN*) trap '' TERM; "$AI_TEST_SLEEP" 6.137; emit late ;;
  *SIGKILL*) kill -KILL $$ ;;   # dies at once with 137: no timeout involved
  *FORK*) trap '"$AI_TEST_SLEEP" 7.137 & exit 0' TERM; "$AI_TEST_SLEEP" 30 & wait $! ;;   # forks inside its TERM handler
  *ERRJSON*) printf '{"event":"init","conversation_id":"deadbeef-0000-4000-8000-000000000000","init":{}}\n'
             printf '{"event":"result","result":{"status":"ERROR","response":"failed"}}\n' ;;   # init ok, result failed
  *EXIT124*) exit 124 ;;   # the worker itself exits with timeout's code, long before the limit
  *OKFAIL*) emit "ok"; exit 7 ;;   # 0.25.3: a SUCCESS result, then a non-zero exit
  *SETSID*) setsid "$AI_TEST_SLEEP" 8.137 & "$AI_TEST_SLEEP" 30 ;;   # 0.25.3: a child in its own session, then the worker hangs
  *NOID*) printf '{"event":"result","result":{"status":"SUCCESS","response":"response without id"}}\n' ;;   # 0.25.4: no init event
  *DETACH*) setsid "$AI_TEST_SLEEP" 9.137 >/dev/null 2>&1 < /dev/null & emit "ok detached" ;;   # 0.25.4: holds no pipe, own session
  *--conversation*) emit "cont $*" ;;   # a continuation: echo the args so the test sees the id
  *)       emit "ok response" ;;
esac
EOF
sed -i "s|@TEST_PID@|$T/worker.pid|g" "$T/bin/agy"
chmod +x "$T/bin/agy"
# codex writes its answer to the -o file, its activity to stdout (the log); prints the real header line
# "session id: <uuid>" ai-task reads; on `exec resume` it echoes its args into the answer
cat > "$T/bin/codex" <<'EOF'
#!/bin/bash
AI_TEST_SLEEP="$(cd "$(dirname "$0")/.." && pwd)/sleep-bin/sleep"
args="$*"; while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -C) cd "$2" || exit 1; shift ;;
  esac
  shift
done
case "$args" in *WRITEFILE*) printf 'written by codex\n' > worker.txt ;; esac
case "$args" in *WRITEFILE_SLEEP*) "$AI_TEST_SLEEP" 5.137 ;; esac
echo "session id: 11111111-2222-3333-4444-555555555555"; echo "exec: ls"; echo "args: $args"
case "$args" in "exec resume "*) echo "$args" > "$out" ;; *) echo "ok codex" > "$out" ;; esac
EOF
chmod +x "$T/bin/codex"
# qwen answers on stdout (text), echoing its args so the test sees --session-id / --resume
cat > "$T/bin/qwen" <<'EOF'
#!/bin/bash
case "$*" in *BGSHORT*) sleep 0.3 ;; esac
echo "qwen $*"
EOF
chmod +x "$T/bin/qwen"
export PATH="$T/bin:$REPO/bin:$PATH" AI_RUNS_DIR="$T/runs" AI_PROJECT="$REPO"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL  %s — %s\n' "$1" "$2"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }

# Reject unsupported tmux before creating a session or showing the worker picker.
mkdir -p "$T/old-tmux"
printf '#!/bin/sh\necho "tmux 3.2a"\n' > "$T/old-tmux/tmux"
chmod +x "$T/old-tmux/tmux"
version_error=$(PATH="$T/old-tmux:$PATH" "$REPO/bin/ai-team" "$T" 2>&1)
version_rc=$?
check "tmux version guard rejects 3.2" "$version_rc" 1
check "tmux version guard explains requirement" "$(printf '%s' "$version_error" | grep -c 'tmux >= 3.3 required')" 1
printf '#!/bin/sh\nexit 0\n' > "$T/old-tmux/claude"
chmod +x "$T/old-tmux/claude"
for version in 'tmux 3.3' 'tmux 3.3a' 'tmux 4.0' 'tmux next-3.4' 'tmux 03.08' 'tmux 2.9a' 'tmux next-3.2' 'tmux unknown'; do
  printf '#!/bin/sh\ncase "$1" in -V) echo "%s";; *) exit 88;; esac\n' "$version" > "$T/old-tmux/tmux"
  version_error=$(PATH="$T/old-tmux:$PATH" timeout 5 "$REPO/bin/ai-team" "$T" </dev/null 2>&1)
  version_rc=$?
  case "$version" in
    'tmux 2.9a'|'tmux next-3.2'|'tmux unknown')
      check "$version is rejected" "$version_rc" 1
      check "$version explains requirement" "$(printf '%s' "$version_error" | grep -c 'tmux >= 3.3 required')" 1 ;;
    *) check "$version passes version guard and reaches the picker" "$(printf '%s' "$version_error" | grep -c 'claude always orchestrates')" 1 ;;
  esac
done
printf '#!/bin/sh\necho "tmux 3.2a"\n' > "$T/old-tmux/tmux"
PATH="$T/old-tmux:$PATH" "$REPO/bin/ai-team" --help >/dev/null
check "Help bypasses unsupported tmux" "$?" 0
newrun() { R="$T/runs/proj/$1"; mkdir -p "$R"; printf 'agy=auto\n' > "$R/team.env"
           printf 'AWAITING TASKS · agy\n' > "$R/agy.log"; export AI_RUN="$R"; }

# Registry must keep the last agent even without a trailing newline.
mkdir -p "$T/registry"
cp "$REPO/share/agents.sh" "$T/registry/agents.sh"
printf 'codex\nagy\nqwen' > "$T/registry/agents.tsv"
registry=$(AI_CLAUDE_WORKERS=0 bash -c 'source "$1"; printf "%s " "${AGENTS[@]}"' _ "$T/registry/agents.sh")
check "Registry without trailing newline preserves the last agent" "$registry" 'codex agy qwen '

# Run security cases here too so the standard team suite keeps these regressions covered.
python3 -I "$REPO/tests/test-security.py" > "$T/security.log" 2>&1
security_rc=$?
[ "$security_rc" -eq 0 ] || cat "$T/security.log"
check "Security regressions: 13 stub cases" "$security_rc" 0

# Review agy regressions: independent processes, bounded waits and cleanup on failure.
python3 - "$REPO" "$T" > "$T/regressions.log" <<'PYREG'
import importlib.util
import os
from pathlib import Path
import signal
import subprocess as sp
import sys
import time
from unittest.mock import patch

repo, temp = map(Path, sys.argv[1:])
spec = importlib.util.spec_from_file_location("background", repo / "share/ai-background.py")
bg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bg)

def check(name, fn):
    try:
        fn()
        print("ok\t" + name, flush=True)
    except Exception as error:
        print("FAIL\t" + name + ": " + str(error).replace("\n", " "), flush=True)

def run_dir(name):
    root = temp / "regressions" / name
    root.mkdir(parents=True)
    (root / "team.env").write_text("agy=auto\ncodex=auto\n")
    return root

def env(root, **extra):
    return dict(os.environ, AI_RUN=str(root), **extra)

def task(root, *args, **extra):
    return sp.run([str(repo / "bin/ai-task"), *args], env=env(root, **extra),
                  capture_output=True, text=True, timeout=20)

def wait(root):
    return sp.run([str(repo / "bin/ai-wait"), "all", "--checkin", "1"],
                  env=env(root), capture_output=True, text=True, timeout=5)

def until(fn, timeout=10):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if fn():
            return
        time.sleep(.03)
    raise AssertionError("deadline")

def alive(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().split()[2] != "Z"
    except FileNotFoundError:
        return False

def killed_foreground():
    root = run_dir("killed")
    p = sp.Popen([str(repo / "bin/ai-task"), "agy", "SLEEP"],
                 env=env(root, AI_STALL_SECS="1"), stdout=sp.DEVNULL,
                 stderr=sp.DEVNULL, start_new_session=True)
    children = []
    try:
        until(lambda: (root / "agy.status").exists())
        time.sleep(.2)
        children = [int(x) for x in Path(f"/proc/{p.pid}/task/{p.pid}/children").read_text().split()]
        # Watcher is the child without AI_TASK_MARK, worker has its own process group.
        watchers = [c for c in children if os.getpgid(c) == p.pid]
        p.kill(); p.wait()
        assert watchers, "watcher not found"
        until(lambda: not any(alive(c) for c in watchers))
        assert task(root, "agy", "x").returncode == 0
        time.sleep(1.3)
        assert (root / "agy.status").read_text().strip() == "done"
        assert wait(root).returncode == 1, "SIGKILL foreground task polluted ai-wait"
    finally:
        if p.poll() is None:
            p.kill(); p.wait()
        for c in children:
            try:
                os.killpg(c, signal.SIGKILL)
            except ProcessLookupError:
                pass
            try:
                os.kill(c, signal.SIGKILL)
            except ProcessLookupError:
                pass

check("watch_log exits after its parent receives SIGKILL", killed_foreground)

def foreground():
    root = run_dir("foreground")
    assert task(root, "agy", "x").returncode == 0
    assert not (root / "jobs").exists(), "foreground created jobs"
    assert wait(root).returncode == 1
check("Foreground tasks do not record jobs", foreground)

def malformed():
    root = run_dir("malformed")
    job = root / "jobs/agy.test"
    job.mkdir(parents=True)
    for value in ("", "invalid"):
        (job / "started").write_text(value)
        (job / "submitted").write_text(value)
        result = wait(root)
        assert result.returncode == 3, result.stderr
check("Empty or invalid timestamps are handled safely", malformed)

def early_error():
    root = run_dir("early")
    assert task(root, "--bg", "--continue", "agy", "x").returncode == 0
    until(lambda: list(root.glob("jobs/*/rc")))
    result = wait(root)
    assert "has no session to continue" in result.stdout, result.stdout
check("ai-wait reports the actual error before startup", early_error)

def relative():
    root = run_dir("relative")
    project = temp / "relative-project"
    project.mkdir()
    result = sp.run([str(repo / "bin/ai-task"), "--bg", "agy", "x"],
                    cwd=temp, env=env(root, AI_PROJECT="./relative-project"),
                    capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    until(lambda: list(root.glob("jobs/*/rc")))
    result = wait(root)
    assert "exit 0" in result.stdout, result.stdout
check("Relative AI_PROJECT works with --bg", relative)

def missing_result():
    root = run_dir("missing-result")
    for name, result in (("agy.bad", None), ("codex.good", "valid result\n")):
        job = root / "jobs" / name
        job.mkdir(parents=True)
        (job / "rc").write_text("0\n")
        if result:
            (job / "result").write_text(result)
    result = wait(root)
    assert result.returncode == 2 and "valid result" in result.stdout, result.stderr
    assert "missing" in result.stderr, result.stderr
    assert not (root / "jobs/agy.bad/reported").exists()
    assert (root / "jobs/codex.good/reported").exists()
    (root / "jobs/agy.bad/result").write_text("recovered result\n")
    retry = wait(root)
    assert retry.returncode == 0 and retry.stdout == "recovered result\n", retry.stderr
check("Missing results do not block other jobs", missing_result)

def timestamps_atomic():
    root = run_dir("timestamps-atomic")
    job = root / "jobs/agy.injected"
    job.mkdir(parents=True)
    (job / "submitted").write_text("123\n")
    bindir = root / "bin"
    bindir.mkdir()
    real_mv = sp.check_output(["which", "mv"], text=True).strip()
    wrapper = bindir / "mv"
    wrapper.write_text('#!/bin/bash\ncase "$1" in */started.tmp)\n'
                       ' test -s "$1" && test ! -e "${1%.tmp}" && touch "$AI_RUN/atomic-start" ;;\n'
                       'esac\nexec ' + real_mv + ' "$@"\n')
    wrapper.chmod(0o755)
    result = task(root, "agy", "x", AI_TASK_JOB=str(job), AI_TASK_BG="1",
                  PATH=str(bindir) + ":" + os.environ["PATH"])
    assert result.returncode == 0, result.stderr
    assert (job / "submitted").read_text() == "123\n", "submitted overwritten"
    assert (root / "atomic-start").exists(), "started was not published through rename"
check("Submitted timestamps persist and started timestamps publish atomically", timestamps_atomic)

def supervisor_permission_error(operation):
    root = run_dir("permission-" + operation)
    job = root / "jobs/agy.mock"
    job.mkdir(parents=True)
    process = sp.CompletedProcess([], 7)
    process.pid = 123456789
    with patch.object(bg.subprocess, "Popen", return_value=process), \
         patch.object(process, "poll", return_value=7, create=True), \
         patch.object(process, "wait", return_value=7, create=True), \
         patch.object(bg.Path, "glob", return_value=[Path("/proc/123456789")]), \
         patch.object(bg.os, "getsid", return_value=process.pid) as getsid, \
         patch.object(bg.os, "kill") as kill, \
         patch.object(bg.signal, "signal"):
        target = getsid if operation == "getsid" else kill
        target.side_effect = PermissionError("access denied")
        assert bg.supervise(job, "", "", ["unused"]) == 0
        target.assert_called_once()
    assert (job / "rc").read_text() == "7\n"
    assert "exit 7" in (job / "result").read_text()

check("supervisor publishes rc after getsid PermissionError",
      lambda: supervisor_permission_error("getsid"))
check("supervisor publishes rc after kill PermissionError",
      lambda: supervisor_permission_error("kill"))

# Deterministic supervisor clock: no real sleeps, no tmux load dependency.
def supervisor(escalation):
    root = run_dir("escalation" if escalation else "poll")
    job = root / "jobs/agy.mock"
    job.mkdir(parents=True)
    clock = [0.0]
    calls, signals, sent_at = [], [], []
    class Process:
        pid = 123456789
        returncode = 0
        def poll(self):
            return -9 if signal.SIGKILL in signals or clock[0] > 15 else None
        def wait(self):
            self.returncode = -9 if signal.SIGKILL in signals else 0
            return self.returncode
        def send_signal(self, sig):
            signals.append(sig)
            sent_at.append((sig, clock[0]))
    def tmux(*args, **kwargs):
        calls.append(clock[0])
        if escalation:
            return sp.CompletedProcess([], 1, "")
        return sp.CompletedProcess([], 1 if len(calls) == 1 else 0, "1 $1")
    def sleep(seconds):
        clock[0] += seconds
    def killpg(pid, sig):
        assert pid == Process.pid
        if sig == 0:
            raise ProcessLookupError
        signals.append(sig)
        sent_at.append((sig, clock[0]))
    with patch.object(bg.subprocess, "Popen", return_value=Process()), \
         patch.object(bg.subprocess, "run", side_effect=tmux), \
         patch.object(bg.time, "monotonic", side_effect=lambda: clock[0]), \
         patch.object(bg.time, "sleep", side_effect=sleep), \
         patch.object(bg.os, "killpg", side_effect=killpg), \
         patch.object(bg, "kill_session", side_effect=lambda sid: killpg(sid, signal.SIGKILL)), \
         patch.object(bg.signal, "signal"):
        bg.supervise(job, "socket", "1 $1", ["unused"])
    if escalation:
        assert all(s in signals for s in (signal.SIGHUP, signal.SIGTERM, signal.SIGKILL)), signals
        assert clock[0] < 15, clock
        assert sent_at[0][1] >= 2, sent_at
        assert sent_at[1][1] - sent_at[0][1] >= 5, sent_at
        assert sent_at[2][1] - sent_at[1][1] >= 2, sent_at
    else:
        assert signal.SIGHUP not in signals, signals
        assert len(calls) <= 16, len(calls)
        assert all(b - a >= .99 for a, b in zip(calls, calls[1:])), calls
check("Supervisor escalates HUP TERM KILL to the process group before the deadline", lambda: supervisor(True))
check("tmux has a one-second timeout and tolerates isolated failures", lambda: supervisor(False))

# Inject failed result publication, preserving rc directory write access.
def publication():
    root = run_dir("publication")
    job = root / "jobs/agy.injected"
    job.mkdir(parents=True)
    (job / "submitted").write_text("123\n")
    bindir = root / "bin"
    bindir.mkdir()
    real_mv = sp.check_output(["which", "mv"], text=True).strip()
    (bindir / "mv").write_text('#!/bin/bash\ncase "$*" in *result.tmp*) exit 1 ;; esac\nexec ' + real_mv + ' "$@"\n')
    (bindir / "mv").chmod(0o755)
    task(root, "agy", "x", AI_TASK_JOB=str(job), AI_TASK_BG="1",
         PATH=str(bindir) + ":" + os.environ["PATH"])
    assert not (job / "rc").exists(), "rc published without result"
    assert (job / "submitted").read_text() == "123\n", "submitted overwritten"
check("Failed publication does not publish rc; submitted timestamp persists", publication)

def git_project(name):
    project = temp / name
    project.mkdir()
    for args in (["init", "-q"], ["config", "user.name", "Test"],
                 ["config", "user.email", "test@example.invalid"]):
        sp.run(["git", "-C", str(project), *args], check=True)
    (project / "base.txt").write_text("initial\n")
    sp.run(["git", "-C", str(project), "add", "."], check=True)
    sp.run(["git", "-C", str(project), "commit", "-qm", "initial"], check=True)
    return project

def guard(commit):
    root = run_dir("guard-commit" if commit else "guard-new")
    project = git_project("git-commit" if commit else "git-new")
    (project / "untracked").mkdir()
    (project / "untracked/old").touch()
    result = task(root, "agy", "GITCOMMIT" if commit else "GITNEW", AI_PROJECT=str(project))
    assert result.returncode == 0 and "WARNING:" in result.stdout, result.stdout
check("Git guard detects changed HEAD", lambda: guard(True))
check("Git guard detects files in untracked directories", lambda: guard(False))

def finish_signal():
    root = run_dir("finish-signal")
    project = git_project("git-finish")
    bindir = root / "bin"
    bindir.mkdir()
    real_git = sp.check_output(["which", "git"], text=True).strip()
    wrapper = bindir / "git"
    wrapper.write_text('#!/bin/bash\nif [[ "$*" == "status --porcelain -uall" ]]; then\n'
                       ' if [ -e "$AI_RUN/checked" ]; then\n'
                       '  if [ ! -e "$AI_RUN/signalled" ]; then\n'
                       '   touch "$AI_RUN/signalled"; kill -HUP "$PPID"; sleep .2\n'
                       '  fi\n else touch "$AI_RUN/checked"; fi\nfi\nexec ' + real_git + ' "$@"\n')
    wrapper.chmod(0o755)
    result = sp.run([str(repo / "bin/ai-task"), "agy", "x"],
                    env=env(root, AI_PROJECT=str(project), PATH=str(bindir) + ":" + os.environ["PATH"]),
                    start_new_session=True, preexec_fn=lambda: signal.signal(signal.SIGHUP, signal.SIG_DFL),
                    capture_output=True, text=True, timeout=20)
    assert (root / "signalled").exists()
    outcomes = [x.split("\t")[1] for x in (root / "agy.tasks").read_text().splitlines()]
    assert result.returncode == 0 and outcomes == ["start", "done"], (result.returncode, outcomes)
check("HUP during finish does not reenter cleanup or change the result", finish_signal)

def layout_mktemp_failed():
    root = run_dir("layout-mktemp")
    bindir = root / "bin"
    bindir.mkdir()
    for name, body in {"mktemp": "exit 1", "mkdir": 'echo mkdir >> "$PROBE"; kill -TERM "$PPID"; exit 99',
                       "tmux": 'echo tmux >> "$PROBE"; exit 99'}.items():
        stub = bindir / name
        stub.write_text("#!/bin/bash\n" + body + "\n")
        stub.chmod(0o755)
    probe = root / "writes"
    result = sp.run(["bash", str(repo / "tests/test-layout.sh")],
                    env=dict(os.environ, PATH=str(bindir) + ":" + os.environ["PATH"], PROBE=str(probe)),
                    capture_output=True, text=True, timeout=5)
    assert result.returncode == 1 and not probe.exists(), (result.returncode, result.stderr)
check("Layout mktemp failure prevents writes and tmux startup", layout_mktemp_failed)

def absent_agent():
    root = run_dir("absent-agent")
    (root / "team.env").write_text("agy=auto\n")
    result = task(root, "--bg", "codex", "x")
    assert result.returncode == 2, result.stdout
    assert sorted(p.name for p in root.iterdir()) == ["team.env"]
check("agent absent: rc 2 without job, ledger or status", absent_agent)

def write_killed():
    root = run_dir("write-killed")
    project = git_project("git-write-killed")
    p = sp.Popen([str(repo / "bin/ai-task"), "--write", "codex", "WRITEFILE_SLEEP"],
                 env=env(root, AI_PROJECT=str(project)), stdout=sp.DEVNULL,
                 stderr=sp.DEVNULL, start_new_session=True)
    wt = root / "wt/codex-1"
    try:
        until(lambda: (wt / "worker.txt").exists())
        p.kill(); p.wait()
        until(lambda: (root / "codex.status").read_text().strip() == "failed")
        assert not wt.exists()
        assert [line.split("\t")[1] for line in (root / "codex.tasks").read_text().splitlines()] == ["start", "failed"]
        assert "+written by codex" in (root / "patches/codex-1.diff").read_text()
        assert "TASK #1 failed (SIGKILL)" in (root / "codex.log").read_text()
    finally:
        if p.poll() is None:
            p.kill(); p.wait()
check("--write saves the patch and cleans the worktree after SIGKILL", write_killed)

def bg_write_killed():
    root = run_dir("bg-write-killed")
    project = git_project("git-bg-write-killed")
    bindir = root / "bin"
    bindir.mkdir()
    real_git = sp.check_output(["which", "git"], text=True).strip()
    wrapper = bindir / "git"
    wrapper.write_text('#!/bin/bash\ncase "$*" in *"add -A"*) sleep 4 ;; esac\nexec ' + real_git + ' "$@"\n')
    wrapper.chmod(0o755)
    assert task(root, "--bg", "--write", "codex", "WRITEFILE_SLEEP", AI_PROJECT=str(project), PATH=str(bindir) + ":" + os.environ["PATH"]).returncode == 0
    wt = root / "wt/codex-1"
    until(lambda: (wt / "worker.txt").exists())
    job = next((root / "jobs").iterdir())
    candidates = []
    for path in Path("/proc").glob("[0-9]*/environ"):
        try:
            if ("AI_TASK_JOB=" + str(job)).encode() in path.read_bytes().split(b"\0"):
                pid = int(path.parent.name)
                if os.getsid(pid) == pid:
                    candidates.append(pid)
        except (OSError, ProcessLookupError):
            pass
    assert len(candidates) == 1, candidates
    os.kill(candidates[0], signal.SIGKILL)
    until(lambda: (job / "rc").exists(), timeout=25)
    assert (job / "rc").read_text().strip() == "137"
    assert not wt.exists(), "orphaned worktree"
    assert "+written by codex" in (root / "patches/codex-1.diff").read_text()
check("--write --bg recovers before supervisor cleanup after SIGKILL", bg_write_killed)

def empty_cleanup():
    root = run_dir("empty-cleanup")
    job = root / "jobs/agy.empty"
    job.mkdir(parents=True)
    start = time.monotonic()
    bg.supervise(job, "", "", [sys.executable, "-c", "import os,signal; os.kill(os.getpid(),signal.SIGKILL)"])
    assert time.monotonic() - start < 1, time.monotonic() - start
check("Cleanup without a process group does not wait", empty_cleanup)

def real_escalation():
    root = run_dir("real-escalation")
    bindir = root / "bin"
    bindir.mkdir()
    real_pgrep = sp.check_output(["which", "pgrep"], text=True).strip()
    wrapper = bindir / "pgrep"
    wrapper.write_text('#!/bin/bash\nsleep 8\nexec ' + real_pgrep + ' "$@"\n')
    wrapper.chmod(0o755)
    task(root, "--bg", "agy", "ESCALATE", PATH=str(bindir) + ":" + os.environ["PATH"])
    until(lambda: (temp / "worker.pid").exists())
    worker = int((temp / "worker.pid").read_text())
    sid = os.getsid(worker)
    job = next((root / "jobs").iterdir())
    supervisor_pid = None
    for path in Path("/proc").glob("[0-9]*/cmdline"):
        try:
            args = path.read_bytes().split(b"\0")
            if b"supervise" in args and str(job).encode() in args:
                supervisor_pid = int(path.parent.name)
        except OSError:
            pass
    assert supervisor_pid
    def members():
        found = []
        for path in Path("/proc").glob("[0-9]*"):
            try:
                pid = int(path.name)
                if os.getsid(pid) == sid and alive(pid):
                    found.append(pid)
            except OSError:
                pass
        return found
    try:
        os.kill(supervisor_pid, signal.SIGTERM)
        until(lambda: (job / "rc").exists(), timeout=25)
        assert (job / "rc").read_text().strip() == "137"
        assert not members(), members()
    finally:
        for pid in members():
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
check("Real --bg escalation leaves no session processes", real_escalation)

def patch_race():
    root = run_dir("patch-race")
    project = git_project("git-patch-race")
    bindir = root / "bin"
    bindir.mkdir()
    real_git = sp.check_output(["which", "git"], text=True).strip()
    wrapper = bindir / "git"
    wrapper.write_text('#!/bin/bash\ncase "$*" in *"worktree remove"*)\n'
                       ' if mkdir "$AI_RUN/killed" 2>/dev/null; then kill -KILL "$PPID"; sleep 1; fi ;;\nesac\nexec ' + real_git + ' "$@"\n')
    wrapper.chmod(0o755)
    result = sp.run([str(repo / "bin/ai-task"), "--write", "codex", "WRITEFILE"], env=env(root, AI_PROJECT=str(project), PATH=str(bindir) + ":" + os.environ["PATH"]), stdout=sp.DEVNULL, stderr=sp.DEVNULL, timeout=20)
    assert result.returncode == -9, result.returncode
    until(lambda: not (root / "wt/codex-1").exists())
    time.sleep(.5)
    assert "+written by codex" in (root / "patches/codex-1.diff").read_text()
check("Nonempty patch survives SIGKILL during worktree removal", patch_race)

def commit_subject():
    root = run_dir("subject")
    project = git_project("git-subject")
    result = task(root, "--write", "codex", "WRITEFILE " + "long" * 100, AI_PROJECT=str(project))
    assert result.returncode == 0, result.stderr
    subject = sp.check_output(["git", "-C", str(project), "log", "-1", "--format=%s", "ai/subject/codex-1"], text=True).strip()
    assert len(subject) == 72, (len(subject), subject)
check("Commit subjects are limited to 72 characters", commit_subject)

def write_docs():
    for filename in ("bin/ai-team", "docs/TEAM_MODE.md"):
        text = (repo / filename).read_text()
        assert "AI_PROJECT=<path>" in text and "Git repository" in text, filename
check("Prompts and documentation explain Git repositories and AI_PROJECT", write_docs)

PYREG
while IFS=$'\t' read -r result label; do
  if [ "$result" = ok ]; then ok "$label"; else bad "$label" "regression"; fi
done < "$T/regressions.log"
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -S warning "$REPO/bin/ai-task" "$REPO/bin/ai-team" "$REPO/bin/ai-pane" "$REPO/bin/ai-wait" "$REPO/tests/test-team.sh" > "$T/shellcheck" 2>&1
  check "shellcheck has no warnings" "$?" 0
else
  echo "  SKIP  shellcheck warning: shellcheck missing"
fi
for workflow in .forgejo/workflows/verify.yml .github/workflows/verify.yml; do
  grep -q 'shellcheck .*bin/ai-wait' "$REPO/$workflow"
  check "$workflow checks ai-wait" "$?" 0
  grep -q 'py_compile .*share/ai-background.py' "$REPO/$workflow"
  check "$workflow compiles ai-background.py" "$?" 0
  awk '
    /apt-get install .* git / { git_install = NR }
    /uses: actions\/checkout@/ { checkout = NR }
    /git config --global --add safe.directory "\$GITHUB_WORKSPACE"/ { trust = NR }
    /name: Public tree hygiene/ { hygiene = NR }
    END { exit !(git_install && git_install < checkout && checkout < trust && trust < hygiene) }
  ' "$REPO/$workflow"
  check "$workflow installs Git before checkout and trusts it before hygiene" "$?" 0
done
if [ "${AI_TEAM_REGRESSIONS_ONLY:-0}" = 1 ]; then
  echo "  $pass ok, $fail failed"
  exit "$(( fail != 0 ))"
fi

# Allow fork/exec to finish before checking for an owned executable.
probe_sleep() {
  local _attempt
  for _attempt in {1..10}; do
    [ -z "$(owned_pids "$AI_TEST_SLEEP $1 ")" ] || return 0
    sleep 0.05
  done
  return 1
}

# Other suites may own identical sleep arguments; only our executable identifies ours.
sleep 5.137 & foreign_sleep=$!
probe_sleep "5.137" >/dev/null
check "process probe: foreign sleep ignored" "$?" 1
kill "$foreign_sleep"; wait "$foreign_sleep" 2>/dev/null || :
"$AI_TEST_SLEEP" 5.137 & own_sleep=$!
probe_sleep "5.137" >/dev/null
check "process probe: own live child detected" "$?" 0
kill "$own_sleep"; wait "$own_sleep" 2>/dev/null || :

# Exercise the stub's actual exec path, not only a directly launched sleep.
"$T/bin/agy" SLEEP > /dev/null & stub_pid=$!
probe_sleep "5.137" >/dev/null
check "process probe: agy SLEEP child detected" "$?" 0
stub_children=$(owned_pids "$AI_TEST_SLEEP 5.137 ")
# shellcheck disable=SC2086  # word-split the owned pid list on purpose
[ -z "$stub_children" ] || kill $stub_children
wait "$stub_pid" 2>/dev/null || :
probe_sleep "5.137" >/dev/null
check "process probe: killed agy SLEEP child absent" "$?" 1

# Isolated stats fixtures: valid task, orphan verdict, invalid outcome.
echo "ai-stats ledger validation"
stats_run="$T/stats/proj/run"
mkdir -p "$stats_run"
printf '1\tdone\t00:00:00\n' > "$stats_run/agy.tasks"
printf '{"agent":"agy","task":1,"verdict":"confirmed"}\n' > "$stats_run/verdicts.jsonl"
out=$(AI_RUNS_DIR="$T/stats" ai-stats --for-orchestrator proj 2>"$T/stats.err"); rc=$?
check "stats: task 1 done + verdict 1 → 1 task, 1 verdict" "$rc:$out" $'0:History for proj (1 runs):\n- agy: precision 100% (n=1: 1 conf, 0 rej, 0 part), 1 tasks, 0 failed — small n, use the profile'
check "Stats accepts a valid ledger without warnings" "$(cat "$T/stats.err")" ""
: > "$stats_run/agy.tasks"
printf '{"agent":"agy","task":999,"verdict":"confirmed"}\n' > "$stats_run/verdicts.jsonl"
out=$(AI_RUNS_DIR="$T/stats" ai-stats --for-orchestrator proj 2>"$T/stats.err"); rc=$?
check "Empty ledger and verdict 999 are ignored with rc 0" "$rc:$out" "0:No previous runs for proj — use the profile."
rm "$stats_run/agy.tasks"
out=$(AI_RUNS_DIR="$T/stats" ai-stats --for-orchestrator proj); rc=$?
check "Pre-ledger runs without .tasks preserve verdicts" "$rc:$out" $'0:History for proj (1 runs):\n- agy: precision 100% (n=1: 1 conf, 0 rej, 0 part), 0 tasks, 0 failed — small n, use the profile'
printf '1\tdone\t00:00:00\n' > "$stats_run/codex.tasks"
out=$(AI_RUNS_DIR="$T/stats" ai-stats --for-orchestrator proj); rc=$?
check "stats: pre-ledger agy, ledger codex → verdict agy preserved" "$rc:$out" $'0:History for proj (1 runs):\n- agy: precision 100% (n=1: 1 conf, 0 rej, 0 part), 0 tasks, 0 failed — small n, use the profile\n- codex: 1 tasks, 0 failed, 0 verified claims'
rm "$stats_run/codex.tasks"
printf '1\tnonsense\t00:00:00\n' > "$stats_run/agy.tasks"
: > "$stats_run/verdicts.jsonl"
out=$(AI_RUNS_DIR="$T/stats" ai-stats --for-orchestrator proj 2>"$T/stats.err"); rc=$?
check "stats: outcome nonsense → line rejected, rc 0" "$rc:$out" "0:No previous runs for proj — use the profile."
grep -q 'ai-stats: .*agy.tasks:1:.*ignored' "$T/stats.err"
check "Stats warns about unknown outcomes on stderr" "$?" 0

echo "ai-task"
newrun r1
ai-task foo x >/dev/null 2>&1; check "unknown agent → rc 2" "$?" 2
check "Unknown agents do not write status" "$([ -e "$R/foo.status" ] && echo yes || echo no)" no
echo OLD > "$R/agy.last.md"
AI_TASK_TIMEOUT=1 ai-task agy SLEEP >/dev/null; check "timeout → rc 124" "$?" 124
check "timeout → status failed" "$(cat "$R/agy.status")" failed
grep -q OLD "$R/agy.last.md" 2>/dev/null; check "Previous responses are deleted" "$(( $? != 0 ))" 1   # gone or empty
ai-task agy EMPTY >/dev/null; check "empty response → rc 1" "$?" 1
ai-task agy SLEEP >/dev/null & P=$!; sleep 1; kill -TERM $P; wait $P; rc=$?
check "TERM → rc 130" "$rc" 130
sleep 1; probe_sleep "5.137" >/dev/null; check "TERM stops the entire worker process tree" "$?" 1
ai-task agy "SLOW a" >/dev/null & sleep 0.3
start=$(date +%s); ai-task agy "SLOW b" >/dev/null; wait
check "flock: second task waits (>=3s)" "$(( $(date +%s) - start >= 3 ))" 1
ai-task agy MIMIC >/dev/null; check "Responses that imitate markers succeed" "$?" 0
check "Ledger counts six tasks without counting output markers" "$(grep -c $'\tstart\t' "$R/agy.tasks")" 6
ai-task agy "SLOW c" >/dev/null & sleep 0.3
ai-task agy "SLOW d" >/dev/null & Q=$!; sleep 0.5; kill -TERM $Q; wait $Q; rc=$?; wait
check "TERM in queue → rc 130" "$rc" 130
check "TERM in queue → footer in log" "$(grep -c 'queued task cancelled' "$R/agy.log")" 1
ai-task agy ORPHAN >/dev/null; start=$(date +%s); AI_TASK_TIMEOUT=5 ai-task agy x >/dev/null
check "Surviving grandchildren do not hold lock FD 9" "$(( $(date +%s) - start < 2 ))" 1
start=$(date +%s); AI_TASK_TIMEOUT=1 ai-task agy HOLDPIPE >/dev/null
check "Timeout covers the entire pipeline without waiting for grandchildren" "$(( $(date +%s) - start < 3 ))" 1
ai-task agy STUBBORN >/dev/null & P=$!; sleep 1; kill -TERM $P; wait $P
sleep 0.5; probe_sleep "6.137" >/dev/null; check "Workers that ignore TERM receive KILL" "$?" 1
ai-task agy SIGKILL >/dev/null; rc=$?
check "KILL instant (137) under limit → failed, not timeout" "$rc:$(tail -1 "$R/agy.tasks" | cut -f2)" "137:failed"
ai-task agy FORK >/dev/null & P=$!; sleep 1; kill -TERM $P; wait $P
sleep 0.5; probe_sleep "7.137" >/dev/null; check "Children forked by TERM handlers receive group KILL" "$?" 1
n_before=$(grep -c . "$R/agy.tasks")
AI_TASK_TIMEOUT=08 ai-task agy x >/dev/null 2>&1; check "AI_TASK_TIMEOUT=08 returns rc 2 without leaving running status" "$?" 2
AI_TASK_TIMEOUT=0 ai-task agy x >/dev/null 2>&1; check "AI_TASK_TIMEOUT=0 → rc 2" "$?" 2
check "Invalid limits do not write ledger entries" "$(grep -c . "$R/agy.tasks")" "$n_before"
printf 'codex=auto\n' >> "$R/team.env"
ai-task codex "task codex" >/dev/null; rc=$?
check "codex returns rc 0 and writes its response through -o" "$rc:$(cat "$R/codex.last.md")" "0:ok codex"
check "codex: ledger 1 done" "$(tail -1 "$R/codex.tasks" | cut -f2)" "done"

echo "ai-task --continue + roles"
R="$T/runs/proj2/rc1"; mkdir -p "$R"; export AI_RUN="$R"   # own project: proj's ai-stats counts stay
printf 'codex=review — find bugs and risks in diff/code\nagy=auto\nqwen=auto\n' > "$R/team.env"
ai-task codex "prima" >/dev/null; rc=$?
check "codex saves the session from the session id header" "$rc:$(cat "$R/codex.session")" "0:11111111-2222-3333-4444-555555555555"
check "Bundled role instructions reach the first task" "$(grep -c 'Find real bugs rather than style issues' "$R/codex.log")" 1
ai-task --continue codex "second" >/dev/null; rc=$?
check "codex --continue uses exec resume with the saved ID" "$rc:$(grep -c '^exec resume 11111111-2222-3333-4444-555555555555 ' "$R/codex.last.md")" "0:1"
check "codex --continue enforces read-only permissions" "$(grep -c -- '-c default_permissions="ai-task"' "$R/codex.last.md")" 1
check "codex --continue omits the repeated role preamble" "$(grep -c 'Find real bugs rather than style issues' "$R/codex.log")" 1
check "codex --continue writes a continuation marker in the log" "$(grep -c '^━━━ TASK #2 · [0-9:]* · continuation ━━━$' "$R/codex.log")" 1
check "codex --continue: ledger 2 tasks" "$(grep -c $'\tstart\t' "$R/codex.tasks")" 2
ai-task --continue agy "without session" >/dev/null 2>&1; check "--continue without session → rc 2" "$?" 2
check "--continue without a session does not write ledger entries" "$([ -e "$R/agy.tasks" ] && echo yes || echo no)" no
printf 'AI_SANDBOX=1\n' >> "$R/team.env"
env -u AI_SANDBOX ai-task agy "prima" >/dev/null; rc=$?
check "task inherits sandbox from team.env when unset" "$rc" 0
AI_SANDBOX='' ai-task agy "invalid empty" >/dev/null 2>&1
check "task rejects explicit empty sandbox" "$?" 2
sed -i '/^AI_SANDBOX=/d' "$R/team.env"
check "agy saves conversation_id from the stream" "$rc:$(cat "$R/agy.session")" "0:570b24ea-f749-4425-95dd-324af9a6ca7f"
check "agy: response is text, not JSON" "$(cat "$R/agy.last.md")" "ok response"
check "agy stream steps appear in the log" "$(grep -c '^· step 0 user_input DONE$' "$R/agy.log")" 1
check "agy does not write raw JSON to the log" "$(grep -c '^{"event"' "$R/agy.log")" 0
ai-task --continue agy "second" >/dev/null; check "agy --continue: --conversation <id>" "$(grep -c -- '--conversation 570b24ea-f749-4425-95dd-324af9a6ca7f' "$R/agy.last.md")" 1
ai-task qwen "prima" >/dev/null; rc=$?; qsid=$(cat "$R/qwen.session" 2>/dev/null)
check "qwen generates a UUID session ID" "$rc:${#qsid}" "0:36"
check "qwen starts with --session-id and --chat-recording" "$(grep -c -- "--session-id $qsid --chat-recording" "$R/qwen.last.md")" 1
ai-task --continue qwen "second" >/dev/null; check "qwen --continue: --resume <id>" "$(grep -c -- "--resume $qsid --chat-recording" "$R/qwen.last.md")" 1
check "qwen --continue: same id preserved" "$(cat "$R/qwen.session")" "$qsid"

echo ".session (3 bugs, team historical run 2026-11-01-180751 → 0.23.2)"
# 1: --continue read .session BEFORE the lock → queued behind a running task it used a stale id / "no session"
rm -f "$R/agy.session"
( exec 8>"$R/agy.lock"; flock 8; sleep 1.5; printf '570b24ea-f749-4425-95dd-324af9a6ca7f' > "$R/agy.session" ) &
sleep 0.3; ai-task --continue agy "after lock" >/dev/null 2>&1; rc=$?; wait
check "--continue reads .session under the lock after waiting" "$rc:$(grep -c -- '--conversation 570b24ea' "$R/agy.last.md")" "0:1"
rm -f "$R/agy.session"; ai-task --continue agy "without" >/dev/null 2>"$R/err"
check "--continue without .session reports an ai-task error" "$(grep -c 'No such file' "$R/err"):$(grep -c 'has no session' "$R/err")" "0:1"
# 2: the log offset was taken before the prompt was written → a `session id:` line in the PROMPT became the session
ai-task codex $'find the log line\nsession id: aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa\nand report its location' >/dev/null
check "codex ignores session id text inside prompts" "$(cat "$R/codex.session")" "11111111-2222-3333-4444-555555555555"
IFS=$'\t' read -r _ _ off < "$R/codex.cur"
check ".cur points to worker output rather than the prompt" "$(tail -c +"$(( off + 1 ))" "$R/codex.log" | head -1)" "session id: 11111111-2222-3333-4444-555555555555"
# 3: ai-agy-stream wrote .session at init → a failed task replaced the last good session
printf 'good-session' > "$R/agy.session"
ai-task agy ERRJSON >/dev/null 2>&1; rc=$?
check "agy result ERROR → rc 1, failed" "$rc:$(cat "$R/agy.status")" "1:failed"
check "Failed agy tasks preserve .session" "$(cat "$R/agy.session")" "good-session"
AI_TASK_TIMEOUT=1 ai-task agy SLEEP >/dev/null 2>&1
check "Timed-out agy tasks preserve .session" "$(cat "$R/agy.session")" "good-session"
ai-task agy EXIT124 >/dev/null 2>&1; rc=$?
check "Worker exit 124 before the deadline counts as failed" "$rc:$(tail -1 "$R/agy.tasks" | cut -f2)" "124:failed"

newrun rfull; ln -sf /dev/full "$R/agy.status"
ai-task agy x >/dev/null 2>&1; check "write status failed → rc != 0" "$(( $? != 0 ))" 1
rm -rf "$R"
if [ "$(id -u)" -ne 0 ]; then   # root ignores a-w
  newrun rledger; : > "$R/agy.tasks"; chmod a-w "$R/agy.tasks"
  ai-task agy x >/dev/null 2>&1; rc=$?; chmod u+w "$R/agy.tasks"
  check "Unwritable start ledger returns rc 1 without starting the worker" "$rc:$(grep -c 'ok response' "$R/agy.log")" "1:0"
  rm -rf "$R"
fi
# 0.25.3 — own project: proj's ai-stats counts stay
R="$T/runs/proj3/r1"; mkdir -p "$R"; printf 'agy=auto\n' > "$R/team.env"; export AI_RUN="$R"
printf old > "$R/agy.session"
ai-task agy OKFAIL >/dev/null; rc=$?
check "agy SUCCESS with rc 7 fails and preserves the previous session" "$rc:$(tail -1 "$R/agy.tasks" | cut -f2):$(cat "$R/agy.session")" "7:failed:old"
check "Failed agy tasks leave no .session.new file" "$([ -e "$R/agy.session.new" ] && echo yes || echo no)" no
ai-task agy x >/dev/null; check "Successful agy task replaces the session after a failure" "$(cat "$R/agy.session")" 570b24ea-f749-4425-95dd-324af9a6ca7f
AI_TASK_TIMEOUT=1 ai-task agy SETSID >/dev/null; rc=$?
sleep 0.3; probe_sleep "8.137" >/dev/null; check "Timeout also stops children detached with setsid" "$rc:$?" "124:1"
printf '4\tstart\t00:00:00\n' >> "$R/agy.tasks"
ai-verdict agy 4 confirmed x >/dev/null 2>&1; check "Verdicts on running tasks return rc 2" "$?" 2
ai-verdict agy 1 rejected x >/dev/null 2>&1; check "Verdicts on failed tasks are accepted" "$?" 0
out=$(ai-verdict agy 01 rejected y); rc=$?
check "Leading-zero task 01 resolves to task 1" "$rc:$out:$(tail -1 "$R/verdicts.jsonl" | grep -c '"task": 1,.*"claim": "y"')" "0:recorded: agy #1 rejected:1"


echo "0.25.4 (full verification, team historical run 2026-11-18-113053)"
R="$T/runs/proj4/r1"; mkdir -p "$R"; printf 'agy=auto\ncodex=auto\n' > "$R/team.env"; export AI_RUN="$R"
ai-task agy doua cuvinte >/dev/null 2>"$R/err"
check "Unquoted tasks return rc 2 with an explanatory message" "$?:$(grep -c 'ONE quoted argument' "$R/err")" "2:1"
check "Unquoted tasks do not start workers" "$([ -e "$R/agy.tasks" ] && echo yes || echo no)" no
ai-task --role >/dev/null 2>&1; check "--role without a value returns rc 2" "$?" 2
ai-task agy x >/dev/null; ai-task agy NOID >/dev/null; rc=$?
check "Successful response without a session ID removes the old session" "$rc:$([ -e "$R/agy.session" ] && echo yes || echo no)" "0:no"
ai-task --continue agy "follow-up" >/dev/null 2>&1; check "--continue without a response session ID returns rc 2" "$?" 2
ai-task agy DETACH >/dev/null; rc=$?
sleep 0.3; probe_sleep "9.137" >/dev/null; check "Successful response also stops detached setsid children" "$rc:$?" "0:1"
ai-task codex "prima" >/dev/null
check "Auto role without --role has no role instructions" "$(grep -c 'Find real bugs rather than style issues' "$R/codex.log")" 0
ai-task --role review codex "second" >/dev/null; rc=$?
check "--role review resolves the label and instructions" "$rc:$(grep -c 'Your role on the team: review — find bugs and risks in diff/code\.' "$R/codex.log"):$(grep -c 'Find real bugs rather than style issues' "$R/codex.log")" "0:1:1"
check "--role: preserved in <agent>.role" "$(cat "$R/codex.role")" "review — find bugs and risks in diff/code"
ai-task codex "third" >/dev/null
check "Role selection persists for subsequent tasks" "$(grep -c 'Your role on the team: review — ' "$R/codex.log")" 2
check "--role preserves the shared team.env file" "$(tr '\n' '|' < "$R/team.env")" "agy=auto|codex=auto|"
ai-task --role "race hunter" codex "fourth" >/dev/null
check "Custom role text has no bundled instructions" "$(grep -c 'Your role on the team: race hunter\.' "$R/codex.log")" 1
ai-task --continue --role verificare codex "fifth" >/dev/null; rc=$?
check "--continue and --role work in either order" "$rc:$(head -1 "$R/codex.role")" "0:verification — inspect tests and edge cases"
check "Updated role instructions reach the continuation prompt" "$(grep -c 'Your role is now: verification — ' "$R/codex.log"):$(grep -c 'Read existing tests and explain their coverage' "$R/codex.log")" "1:1"
ai-task --role "a doua parere" codex "sixth" >/dev/null
check "Short role labels resolve bundled role files" "$(head -1 "$R/codex.role")" "second-opinion — challenge the plan and find gaps"
# a continuation that prints no id keeps the session it resumed (review codex on the diff)
printf 'resumed-session' > "$R/agy.session"
ai-task --continue agy NOID >/dev/null; rc=$?
check "Successful continuation without a new ID preserves the resumed session" "$rc:$(cat "$R/agy.session" 2>/dev/null)" "0:resumed-session"

echo "watchdog + git guard"
# Own project: keep the historical ai-stats counts below unchanged.
R="$T/runs/watch/r1"; mkdir -p "$R"; printf 'agy=auto\n' > "$R/team.env"; export AI_RUN="$R"
wait_state() {
  local _
  for _ in {1..100}; do
    [ "$(cat "$R/agy.status" 2>/dev/null)" = "$1" ] && return 0
    sleep 0.1
  done
  return 1
}
AI_STALL_SECS=1 ai-task agy WATCH > "$R/out" & P=$!
wait_state stalled; check "No new log activity sets stalled status" "$?" 0
check "bar shows stalled" "$(ai-pane --bar "$R" | grep -c 'agy ! stalled')" 1
wait_state running; check "New log activity sets running status" "$?" 0
wait "$P"; rc=$?
check "Watchdog does not kill the task" "$rc:$(cat "$R/agy.status")" "0:done"
sleep 1.3
check "watchdog stopped after finish" "$(cat "$R/agy.status")" "done"
AI_STALL_SECS=1 AI_TASK_TIMEOUT=2 ai-task agy SLEEP >/dev/null; rc=$?
sleep 1.3
check "watchdog stopped after timeout" "$rc:$(cat "$R/agy.status")" "124:failed"
AI_STALL_SECS=1 python3 -c 'import os,signal,sys; signal.signal(signal.SIGHUP,signal.SIG_DFL); os.execvp(sys.argv[1],sys.argv[1:])' ai-task agy SLEEP >/dev/null & P=$!
wait_state stalled
kill -HUP "$P"; wait "$P"; rc=$?
sleep 1.3
check "HUP stops worker and watchdog" "$rc:$(cat "$R/agy.status")" "130:failed"
AI_STALL_SECS=0 ai-task agy x >/dev/null 2>&1; check "AI_STALL_SECS=0 → rc 2" "$?" 2

R="$T/runs/watch/git"; mkdir -p "$R"; printf 'agy=auto\n' > "$R/team.env"; export AI_RUN="$R"
mkdir -p "$T/git-project"
git -C "$T/git-project" init -q
touch "$T/git-project/removed"
AI_PROJECT="$T/git-project" ai-task agy GITTOUCH > "$R/git-out"; rc=$?
check "Git guard preserves rc" "$rc" 0
check "Git guard warns in the response" "$(grep -c '^WARNING: working tree changed during the task$' "$R/git-out")" 1
check "Git guard warns in the log" "$(grep -c '^WARNING: working tree changed during the task$' "$R/agy.log")" 1
check "Git guard shows added lines" "$(grep -c '^+ ?? changed$' "$R/git-out")" 1
check "Git guard shows removed lines" "$(grep -c '^- ?? removed$' "$R/git-out")" 1
check "Warning follows the header" "$(sed -n '2p' "$R/git-out")" "WARNING: working tree changed during the task"
check "Git guard mentions parallel tasks" "$(grep -c 'the orchestrator or another parallel task may have changed it' "$R/git-out")" 1
AI_PROJECT="$T/git-project" ai-task agy x > "$R/git-clean"; rc=$?
check "Unchanged dirty repositories produce no warning" "$rc:$(grep -c '^WARNING:' "$R/git-clean")" "0:0"

echo "ai-task --bg + ai-wait"
# Dedicated runs keep the historical stats unchanged.
bg_run() {
  R="$T/runs/background/$1"
  mkdir -p "$R"
  printf 'agy=auto\nqwen=auto\n' > "$R/team.env"
  export AI_RUN="$R"
}
bg_run immediate
start=${EPOCHREALTIME/./}
ai-task --bg agy BGLONG > "$R/launch"; rc=$?
elapsed=$(( ${EPOCHREALTIME/./} - start ))
check "--bg returns under 1s" "$rc:$(( elapsed < 1000000 ))" "0:1"
check "--bg confirms startup without guessing task numbers" "$(cat "$R/launch")" "started: agy (queued)"
ai-wait all --checkin 10 > "$R/result"; rc=$?
check "--bg finishes and publishes response" "$rc:$(cat "$R/agy.last.md")" "0:bg long"
check "ai-wait prints the response header" "$(head -1 "$R/result")" "=== agy · task #1 · exit 0 ==="
check "rc final persistent" "$(cat "$R"/jobs/agy.*/rc)" 0
ai-wait any --checkin 1 > "$R/again"; rc=$?
check "Repeated ai-wait calls do not repeat responses" "$rc:$(wc -c < "$R/again" | tr -d ' ')" "1:0"

bg_run first
ai-task --bg agy BGLONG >/dev/null
ai-task --bg qwen BGSHORT >/dev/null
ai-wait any --checkin 10 > "$R/first"; rc=$?
check "any reports the first completed task" "$rc:$(grep -c '^=== qwen ' "$R/first"):$(grep -c '^=== agy ' "$R/first")" "0:1:0"
ai-wait all --checkin 10 > "$R/rest"; rc=$?
check "Remaining results are reported separately" "$rc:$(grep -c '^=== agy ' "$R/rest"):$(grep -c '^=== qwen ' "$R/rest")" "0:1:0"

bg_run all
ai-task --bg agy BGLONG >/dev/null
ai-task --bg qwen BGSHORT >/dev/null
ai-wait all --checkin 10 > "$R/all"; rc=$?
check "all waits for both tasks" "$rc:$(grep -c '^=== ' "$R/all"):$(cat "$R/agy.status")" "0:2:done"

bg_run checkin
AI_STALL_SECS=1 ai-task --bg agy SLEEP >/dev/null
ai-wait any --checkin 1 > "$R/checkin"; rc=$?
check "checkin without a result returns rc 3" "$rc" 3
check "checkin reports the current task" "$(grep -c '^in progress: agy · task #[0-9]* · [0-9]*s · \(running\|stalled\)$' "$R/checkin")" 1
ai-wait all --checkin 10 >/dev/null
bg_run empty
ai-wait any > "$R/empty"; check "without tasks → rc 1" "$?" 1
ai-wait none >/dev/null 2>&1; check "invalid mode → rc 2" "$?" 2
ai-wait all --checkin 0 >/dev/null 2>&1; check "checkin invalid → rc 2" "$?" 2

bg_run queue
ai-task --bg agy BGLONG >/dev/null
ai-task --bg agy BGLONG >/dev/null
ai-wait all --checkin 15 > "$R/queue"; rc=$?
check "Two --bg tasks for the same agent are both reported" "$rc:$(grep -c '^=== agy ' "$R/queue")" "0:2"
check "First task receives number 1" "$(grep -c '^=== agy · task #1 · exit 0 ===$' "$R/queue")" 1
check "Second task receives number 2" "$(grep -c '^=== agy · task #2 · exit 0 ===$' "$R/queue")" 1
check "flock serializes start and done events" "$(cut -f2 "$R/agy.tasks" | paste -sd,)" "start,done,start,done"
ai-wait all > "$R/repeat"; check "Queued tasks are not reported twice" "$?" 1

bg_run failed
ai-task --bg agy EMPTY >/dev/null
ai-wait all --checkin 10 > "$R/failed"; rc=$?
check "ai-wait reports worker failures with its own rc 0" "$rc:$(head -1 "$R/failed")" "0:=== agy · task #1 · exit 1 ==="

R="$T/runs/proj/r1"; export AI_RUN="$R"   # back to r1: the ai-verdict cases below use it

echo "ai-verdict"
ai-verdict agy 6 confirmed $'ok\n━━━ TASK fake' >/dev/null; check "Claims containing newlines are accepted" "$?" 0
check "Newlines cannot forge log entries" "$(grep -c '^━━━ TASK fake' "$R/agy.log")" 0
ai-verdict agy 6 confirmed "a$(printf '\xe2\x80\xa8')b" >/dev/null; check "Claims containing U+2028 are accepted" "$?" 0
ai-verdict agy 99 confirmed x >/dev/null 2>&1; check "Missing tasks return rc 2" "$?" 2
ai-verdict $'zz\nagy' 1 confirmed x >/dev/null 2>&1; check "agent with newline → rc 2" "$?" 2
ai-verdict agy 1 maybe x >/dev/null 2>&1; check "verdict invalid → rc 2" "$?" 2
n_before=$(wc -l < "$R/verdicts.jsonl")
chmod a-w "$R/agy.log"; ai-verdict agy 1 rejected x >/dev/null 2>&1; rc=$?; chmod u+w "$R/agy.log"
check "write failed → rc != 0" "$(( rc != 0 ))" 1
check "Unwritable logs prevent verdict persistence" "$(wc -l < "$R/verdicts.jsonl")" "$n_before"
n_before=$(wc -l < "$R/verdicts.jsonl"); log_before=$(wc -l < "$R/agy.log")
out=$(ai-verdict agy 06 confirmed "a$(printf '\xe2\x80\xa8')b" "another check"); rc=$?
check "verdict unchanged → rc 0, already recorded" "$rc:$out" "0:already recorded: agy #6 confirmed"
check "Duplicate verdicts do not duplicate JSONL or log entries" "$(wc -l < "$R/verdicts.jsonl"):$(wc -l < "$R/agy.log")" "$n_before:$log_before"
ai-verdict qwen 1 confirmed x >/dev/null 2>&1; check "Valid agents absent from team.env return rc 2" "$?" 2
ai-verdict agy 0 confirmed x >/dev/null 2>&1; check "task# 0 → rc 2" "$?" 2
ai-verdict agy abc confirmed x >/dev/null 2>&1; check "task# non-numeric → rc 2" "$?" 2
ai-verdict agy 6 partial "halfway" $'checked\nwith grep' >/dev/null; check "verdict partial + how → rc 0" "$?" 0
check "partial → ≈ in log" "$(grep -c '^≈ verdict task #6: partial — halfway$' "$R/agy.log")" 1
check "how is stored on one JSONL line" "$(tail -1 "$R/verdicts.jsonl" | grep -c '"how": "checked with grep"')" 1

cp "$R/verdicts.jsonl" "$T/verdicts-before-corrupt"
printf '\xff\n' >> "$R/verdicts.jsonl"
out=$(ai-verdict agy 6 rejected "after corrupt line"); rc=$?
check "Verdicts persist after invalid bytes" "$rc:$out:$(tail -1 "$R/verdicts.jsonl" | grep -c '"claim": "after corrupt line"')" "0:recorded: agy #6 rejected:1"
cp "$T/verdicts-before-corrupt" "$R/verdicts.jsonl"
check "U+2028 is normalized in logged claims" "$(grep -c '^✓ verdict task #6: confirmed — a b$' "$R/agy.log")" 1

echo "ai-verdict self-improve"
saved_run="$AI_RUN"
R="$T/runs/observations/r1"; mkdir -p "$R"
printf 'agy=auto\n' > "$R/team.env"
printf '1\tstart\t12:00\topus\n1\tdone\t12:01\n' > "$R/agy.tasks"
export AI_RUN="$R" AI_SELF_IMPROVE="$T/record.py" RECORD_LOG="$T/record.jsonl"
cat > "$AI_SELF_IMPROVE" <<'PYRECORD'
import json, os, subprocess, sys, time
from pathlib import Path
# The verdict must already be durable when record starts.
assert Path(os.environ["AI_RUN"], "verdicts.jsonl").read_text().strip()
with open(os.environ["RECORD_LOG"], "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\n")
if os.environ.get("RECORD_MODE") == "fail":
    print("stub failure", file=sys.stderr)
    sys.exit(1)
if os.environ.get("RECORD_MODE") == "slow":
    child = subprocess.Popen(["sleep", "30"])
    pid_file = Path(os.environ["RECORD_PID"])
    tmp = pid_file.with_suffix(".tmp")
    tmp.write_text(str(child.pid))
    os.replace(tmp, pid_file)
    time.sleep(30)
PYRECORD
# Compare the actual worker project with the observation scope in each context.
mkdir -p "$T/scope-outside" "$T/scope-explicit"
for scope_case in explicit dot relative subdir outside; do
  scope_run="$T/runs/scope/$scope_case"; mkdir -p "$scope_run"
  printf 'agy=auto\n' > "$scope_run/team.env"
  (
    unset AI_PROJECT
    case "$scope_case" in
      explicit) cd "$REPO/bin" || exit; export AI_PROJECT="$T/scope-explicit" ;;
      dot) cd "$REPO/bin" || exit; export AI_PROJECT=. ;;
      relative) cd "$T" || exit; export AI_PROJECT=./scope-explicit ;;
      subdir) cd "$REPO/bin" || exit ;;
      outside) cd "$T/scope-outside" || exit ;;
    esac
    export AI_RUN="$scope_run" RECORD_LOG="$scope_run/record.jsonl"
    ai-task agy PROJECT_SCOPE >/dev/null &&
      ai-verdict agy 1 rejected "scope comparison" >/dev/null
  )
  scope_rc=$?
  scope_match=$(python3 - "$scope_run" <<'PYSCOPE'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
args = json.loads((root / "record.jsonl").read_text())
print("--scope=" + (root / "agy.last.md").read_text().strip() in args)
PYSCOPE
)
  check "scope ai-task = ai-verdict: $scope_case" "$scope_rc:$scope_match" "0:True"
done
# CDPATH output and AI_PROJECT=- must not leak into the recorded scope.
for scope_case in cdpath dash; do
  (
    cd "$T" || exit
    export CDPATH="$T" AI_PROJECT=scope-explicit
    if [ "$scope_case" = dash ]; then export AI_PROJECT=- OLDPWD="$T/scope-explicit"; fi
    ai-verdict agy 1 rejected "scope $scope_case" > "$T/scope-out" 2> "$T/scope-err"
  )
  check "Scope $scope_case returns rc 0 with clean stdout" "$?:$(cat "$T/scope-out")" "0:recorded: agy #1 rejected"
  check "Scope $scope_case produces an absolute path without extra output" "$(python3 - "$RECORD_LOG" "$T/scope-explicit" <<'PYCDPATH'
import json, sys
args = json.loads(open(sys.argv[1]).readlines()[-1])
print("--scope=" + sys.argv[2] in args)
PYCDPATH
)" True
done
mkdir -p "$T/deleted-project"; rmdir "$T/deleted-project"
for improve in off "$AI_SELF_IMPROVE"; do
  AI_PROJECT="$T/deleted-project" AI_SELF_IMPROVE="$improve" ai-verdict agy 1 rejected "missing project $improve" > "$T/scope-out" 2> "$T/scope-err"
  check "project deleted ($improve): verdict persisted, rc 0" "$?:$(tail -1 "$R/verdicts.jsonl" | grep -c 'missing project')" "0:1"
  expected=0; [ "$improve" = off ] || expected=1
  check "Deleted project ($improve) only warns about self-improve" "$(grep -c '^ai-verdict: warning:' "$T/scope-err")" "$expected"
done
mkdir -p "$T/deleted-cwd"
(
  cd "$T/deleted-cwd" || exit
  rmdir "$T/deleted-cwd"
  unset AI_PROJECT
  ai-verdict agy 1 rejected "deleted cwd" > "$T/scope-out" 2> "$T/scope-err"
)
check "cwd deleted without AI_PROJECT: verdict persisted, rc 0" "$?:$(tail -1 "$R/verdicts.jsonl" | grep -c 'deleted cwd')" "0:1"
check "Deleted cwd without AI_PROJECT warns about self-improve" "$(grep -c '^ai-verdict: warning: project dir missing:' "$T/scope-err")" 1
# Keep the existing observation-count assertions independent of these cases.
: > "$RECORD_LOG"
ai-verdict agy 1 rejected "claim rejected" "reviewer codex: checked diff" >/dev/null
check "Rejected verdicts record one observation" "$?:$(wc -l < "$RECORD_LOG")" "0:1"
args_ok=$(python3 - "$RECORD_LOG" <<'PYARGS'
import json, os, sys
args = json.loads(open(sys.argv[1]).readline())
expected = {"--scope": os.environ["AI_PROJECT"],
            "--pattern": "ai-verdict-agy-opus", "--kind": "failure", "--source": "agent",
            "--task": "observations/r1/agy#1", "--lesson": "claim rejected",
            "--evidence": "orchestrator: rejected — reviewer codex: checked diff"}
print(args[0] == "record" and dict(arg.split("=", 1) for arg in args[1:]) == expected)
PYARGS
)
check "Record accepts arguments with distinct model and identity" "$args_ok" True
ai-verdict agy 1 rejected "claim rejected" "other evidence" >/dev/null
check "Duplicate verdicts do not record another observation" "$?:$(wc -l < "$RECORD_LOG")" "0:1"
ai-verdict agy 1 confirmed "claim confirmed" >/dev/null
check "confirmed: without record" "$?:$(wc -l < "$RECORD_LOG")" "0:1"
ai-verdict agy 1 partial "claim partial" "reviewer: checked tests" >/dev/null
check "partial: record" "$?:$(wc -l < "$RECORD_LOG")" "0:2"
RECORD_MODE=fail ai-verdict agy 1 rejected "stub fails" > "$R/out" 2> "$R/err"; rc=$?
check "Failed recording preserves verdicts and stderr with rc 0 and a warning" "$rc:$(grep -c 'stub fails' "$R/verdicts.jsonl"):$(grep -c '^ai-verdict: warning:' "$R/err"):$(grep -c '^stub failure$' "$R/err")" "0:1:1:1"
RECORD_MODE=fail ai-verdict agy 1 rejected "sk-1234567890abcdefghijklmnop" >/dev/null 2> "$R/err"; rc=$?
check "Failed recording warns without exposing secret claims" "$rc:$(grep -c 'observation not recorded (rc=1)' "$R/err"):$(grep -c 'sk-1234567890' "$R/err")" "0:1:0"
python3 - "$R" <<'PYTIMEOUT'
import ctypes, os, subprocess, sys, time
from pathlib import Path
# Reap the killed grandchild here, including on hosts whose PID 1 does not reap.
assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
root = Path(sys.argv[1])
started = time.monotonic()
with (root / "err").open("w") as err:
    result = subprocess.run(["ai-verdict", "agy", "1", "rejected", "stub times out"],
        env=dict(os.environ, RECORD_MODE="slow", RECORD_PID=str(root / "child.pid"),
                 AI_SELF_IMPROVE_TIMEOUT="2"), stdout=subprocess.DEVNULL, stderr=err, timeout=5)
pid = int((root / "child.pid").read_text())
_, status = os.waitpid(pid, 0)
assert result.returncode == 0 and time.monotonic() - started < 5
assert os.waitstatus_to_exitcode(status) == -9
assert not Path(f"/proc/{pid}").exists()
PYTIMEOUT
check "record timeout: rc 0 under 5s, grandchild removed" "$?" 0
check "Recording timeout preserves verdicts and warns" "$(grep -c 'stub times out' "$R/verdicts.jsonl"):$(grep -c '^ai-verdict: warning:' "$R/err")" "1:1"
ai-verdict agy 1 rejected '--no-verify' >/dev/null
check "Claims with leading minus signs remain intact" "$(python3 -c 'import json,sys; print("--lesson=--no-verify" in json.loads(open(sys.argv[1]).readlines()[-1]))' "$RECORD_LOG")" True
printf '1\tstart\t12:00\n1\tdone\t12:01\n' > "$R/agy.tasks"
AI_PROJECT="" ai-verdict agy 1 partial "no model" >/dev/null
check "Missing model, pattern suffix and scope use fallbacks" "$(python3 -c 'import json,os,sys; a=json.loads(open(sys.argv[1]).readlines()[-1]); print("--pattern=ai-verdict-agy" in a and "--scope="+os.getcwd() in a)' "$RECORD_LOG")" True
printf '\xff\n' >> "$R/agy.tasks"
ai-verdict agy 1 rejected "invalid task byte" >/dev/null
check "tasks UTF-8 invalid: rc 0" "$?" 0
for timeout in text '' nan 0; do
  n_before=$(wc -l < "$RECORD_LOG")
  AI_SELF_IMPROVE_TIMEOUT="$timeout" ai-verdict agy 1 rejected "timeout $timeout" >/dev/null 2> "$R/err"; rc=$?
  check "Timeout $timeout returns rc 0, warns and calls the stub" "$rc:$(grep -c '^ai-verdict: warning:' "$R/err"):$(wc -l < "$RECORD_LOG")" "0:1:$((n_before + 1))"
done
real_engine="${AI_SELF_IMPROVE_TEST_SCRIPT:-$HOME/.claude/skills/self-improve/scripts/self_improve.py}"
if [ -f "$real_engine" ]; then
  real_engine=$(readlink -f "$real_engine")
  mkdir -p "$T/fake-home"
  long_claim=$(python3 -c 'print("x" * 1500)')
  HOME="$T/fake-home" CODEX_SELF_IMPROVE_HOME="$T/self-improve-store" AI_SELF_IMPROVE="$real_engine" ai-verdict agy 1 rejected "$long_claim" > "$R/out" 2> "$R/err"; rc=$?
  check "Real self-improve rejects a 1500-character claim without recording it" "$rc:$(grep -c '^ai-verdict: warning:' "$R/err"):$(find "$T/self-improve-store" -name observations.jsonl -type f -size +0c 2>/dev/null | wc -l)" "0:1:0"
  secret_claim=$(python3 -c 'print("a" * 985 + " sk-1234567890abcdefghijklmnop")')
  HOME="$T/fake-home" CODEX_SELF_IMPROVE_HOME="$T/self-improve-store" AI_SELF_IMPROVE="$real_engine" ai-verdict agy 1 rejected "$secret_claim" > "$R/out" 2> "$R/err"; rc=$?
  check "Real self-improve rejects secrets with rc 0 and a warning" "$rc:$(grep -c '^ai-verdict: warning:' "$R/err")" "0:1"
  check "Real self-improve leaves no secret fragments in the store or Git" "$(python3 - "$T/self-improve-store" <<'PYSECRET'
import sys
from pathlib import Path
root = Path(sys.argv[1])
print(not any(b"sk-1234567890" in p.read_bytes() for p in root.rglob("*") if p.is_file()))
PYSECRET
)" True
  HOME="$T/fake-home" CODEX_SELF_IMPROVE_HOME="$T/self-improve-store" AI_SELF_IMPROVE="$real_engine" ai-verdict agy 1 rejected "real isolated observation" > "$R/out" 2> "$R/err"
  check "self-improve real: rc 0" "$?" 0
  check "Real self-improve records in an isolated store" "$(python3 - "$T/self-improve-store/observations.jsonl" <<'PYREAL'
import json, sys
from pathlib import Path
p = Path(sys.argv[1])
print(p.is_file() and any(json.loads(line)["lesson"] == "real isolated observation" for line in p.read_text().splitlines()))
PYREAL
)" True
else
  echo "  SKIP self-improve real (long claim, secret, observation): script absent: $real_engine"
fi
n_before=$(wc -l < "$RECORD_LOG")
AI_SELF_IMPROVE=off ai-verdict agy 1 rejected "disabled" >/dev/null
check "off: rc 0, without record" "$?:$(wc -l < "$RECORD_LOG")" "0:$n_before"
AI_SELF_IMPROVE="$T/absent.py" ai-verdict agy 1 rejected "missing" >/dev/null 2> "$R/err"
check "Absent script is silently skipped" "$?:$(wc -l < "$RECORD_LOG"):$(grep -c '^ai-verdict: warning:' "$R/err")" "0:$n_before:0"
export AI_SELF_IMPROVE=off AI_RUN="$saved_run"
R="$AI_RUN"

echo "ai-stats"
out=$(ai-stats proj); line=$(echo "$out" | grep '^  agy')
check "tasks = ledger (13)" "$(echo "$line" | awk '{print $2}')" 13
check "failed = 2xtimeout+empty+3xTERM+KILL (7)" "$(echo "$line" | awk '{print $3}')" 7
check "Timeout count ignores MIMIC output and immediate rc 137" "$(echo "$line" | awk '{print $4}')" 2
check "quota = 0 for ordinary failures" "$(echo "$line" | awk '{print $5}')" 0
check "verdict with U+2028 counted (conf 2)" "$(echo "$line" | awk '{print $7}')" 2
newrun r2   # team created, no task yet — must not count
check "Runs without tasks do not enter history" "$(ai-stats --for-orchestrator proj | head -1)" "History for proj (1 runs):"
check "Projects without runs report the expected message" "$(ai-stats --for-orchestrator other)" \
  "No previous runs for other — use the profile."
ai-stats --for-orchestrator "" >/dev/null 2>&1; check "project empty → rc 2" "$?" 2
ai-stats --for-orchestrator ../x >/dev/null 2>&1; check "project path → rc 2" "$?" 2
ai-stats --for-orchestrator .hidden >/dev/null 2>&1; check "Hidden project names are accepted without allowing traversal" "$?" 0
ai-stats .. >/dev/null 2>&1; check "project '..' → rc 2" "$?" 2
ai-stats proj other >/dev/null 2>&1; check "Multiple project arguments return rc 2" "$?" 2
mkdir -p "$T/runs/proj/r3"; : > "$T/runs/proj/r3/agy.tasks"; printf '{"agent":"agy","verdict":"rejected","claim":"x"}\n' > "$T/runs/proj/r3/verdicts.jsonl"
printf '[]\nnull\n' >> "$T/runs/proj/r3/verdicts.jsonl"
check "Verdict-only runs without tasks are ignored" "$(ai-stats --for-orchestrator proj | head -1)" "History for proj (1 runs):"

echo "ai-task --write"
mkdir -p "$T/write-project" "$T/write-runs/write-run"
git -C "$T/write-project" init -q
git -C "$T/write-project" config user.name "Test"
git -C "$T/write-project" config user.email "test@example.invalid"
printf 'initial\n' > "$T/write-project/base.txt"
git -C "$T/write-project" add base.txt
git -C "$T/write-project" commit -qm initial
printf 'dirty\n' >> "$T/write-project/base.txt"
printf 'untracked\n' > "$T/write-project/local.txt"
AI_PROJECT="$T/write-project"; AI_RUN="$T/write-runs/write-run"
export AI_PROJECT AI_RUN
printf 'codex=auto\nagy=auto\nqwen=auto\n' > "$AI_RUN/team.env"
before=$(git -C "$AI_PROJECT" status --porcelain)
head_before=$(git -C "$AI_PROJECT" rev-parse HEAD)
base_before=$(cat "$AI_PROJECT/base.txt")
out=$(ai-task --write --role implementare codex WRITEFILE); rc=$?
check "--write → rc 0" "$rc" 0
check "--write reports PATCH" "$(printf '%s\n' "$out" | grep -c '^PATCH: .*codex-1.diff · branch ai/write-run/codex-1 ·')" 1
check "--write warns about uncommitted changes" "$(printf '%s\n' "$out" | grep -c 'uncommitted project changes are NOT in the worktree')" 1
check "--write patch contains the new file" "$(grep -c '^+written by codex$' "$AI_RUN/patches/codex-1.diff")" 1
check "--write branch contains commit" "$(git -C "$AI_PROJECT" log -1 --format=%s ai/write-run/codex-1)" "ai-task codex #1: WRITEFILE"
check "--write branch contains the new file" "$(git -C "$AI_PROJECT" show ai/write-run/codex-1:worker.txt)" "written by codex"
check "--write preserves the main working tree status" "$(git -C "$AI_PROJECT" status --porcelain)" "$before"
check "--write preserves the main HEAD" "$(git -C "$AI_PROJECT" rev-parse HEAD)" "$head_before"
check "--write preserves the main file contents" "$(cat "$AI_PROJECT/base.txt")" "$base_before"
check "--write does not create worker.txt in the main project" "$([ -e "$AI_PROJECT/worker.txt" ] && echo yes || echo no)" no
check "--write worktree disappears" "$([ -e "$AI_RUN/wt/codex-1" ] && echo yes || echo no)" no
check "--write worktree unregistered" "$(git -C "$AI_PROJECT" worktree list --porcelain | grep -c '^worktree ')" 1
check "--write sandbox workspace-write" "$(grep -c -- 'extends=":workspace".*-C .*wt/codex-1' "$AI_RUN/codex.log")" 1
out=$(ai-task --write codex NOTHING); rc=$?
check "--write with no changes reports an empty patch" "$rc:$(printf '%s\n' "$out" | grep '^PATCH:')" "0:PATCH: no changes"
ai-task --write agy x >/dev/null 2>&1
check "--write agy → rc 2" "$?" 2
ai-task --write qwen x >/dev/null 2>"$T/write-qwen.err"; rc=$?
check "--write qwen returns rc 2 and explains the restriction" "$rc:$(grep -c -- '--write is only for codex/Claude workers' "$T/write-qwen.err")" "2:1"
ai-task --write --continue codex x >/dev/null 2>&1
check "--write --continue → rc 2" "$?" 2
mkdir -p "$T/not-git"
AI_PROJECT="$T/not-git" ai-task --write codex x >/dev/null 2>&1
check "--write outside a Git repository returns rc 2" "$?" 2

ai-task --write --bg codex WRITEFILE >/dev/null
ai-wait all --checkin 10 > "$T/write-bg-result"
check "--write --bg publishes PATCH" "$(grep -c '^PATCH: .*codex-3.diff · branch ai/write-run/codex-3 ·' "$T/write-bg-result")" 1
check "--write --bg worktree disappears" "$([ -e "$AI_RUN/wt/codex-3" ] && echo yes || echo no)" no

AI_TASK_TIMEOUT=1 ai-task --write codex WRITEFILE_SLEEP > "$T/write-timeout"
check "--write timeout → rc 124" "$?" 124
check "--write timeout preserves partial patches" "$(grep -c '^+written by codex$' "$AI_RUN/patches/codex-4.diff")" 1
check "--write timeout cleans worktree" "$([ -e "$AI_RUN/wt/codex-4" ] && echo yes || echo no)" no

for sig in INT TERM HUP; do
  next=$(($(grep -c $'\tstart\t' "$AI_RUN/codex.tasks") + 1))
  # Python resets inherited SIGINT before exec; Bash `cmd &` can inherit INT ignored.
  python3 - "$sig" "$AI_RUN/wt/codex-$next/worker.txt" > "$T/write-signal" <<'PY'
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

def reset_int():
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    signal.signal(signal.SIGHUP, signal.SIG_DFL)

p = subprocess.Popen(
    ["ai-task", "--write", "codex", "WRITEFILE_SLEEP"],
    start_new_session=True, preexec_fn=reset_int,
)
deadline = time.monotonic() + 10
while not Path(sys.argv[2]).exists() and p.poll() is None and time.monotonic() < deadline:
    time.sleep(0.02)
os.kill(p.pid, getattr(signal, "SIG" + sys.argv[1]))
sys.exit(p.wait(timeout=15))
PY
  check "--write $sig → rc 130" "$?" 130
  check "--write $sig preserves partial patches" "$(grep -c '^+written by codex$' "$AI_RUN/patches/codex-$next.diff")" 1
  check "--write $sig cleans worktree" "$([ -e "$AI_RUN/wt/codex-$next" ] && echo yes || echo no)" no
done
check "--write preserves the main project after all exit paths" "$(git -C "$AI_PROJECT" status --porcelain)" "$before"

# Claude workers: stub verifies routing without API calls.
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
[ -z "${AI_RUN:-}" ] || exit 90
# Capture settings structurally: no API calls and no secret files opened.
if true; then
  args=("$@")
  for ((i=0; i<${#args[@]}; i++)); do
    if [ "${args[i]}" = --settings ]; then
      printf '%s\n' "${args[i+1]}" > "@TEST_SETTINGS@"
    fi
  done
fi
case "$*" in
  *QUEUE_FIRST*)
    touch '@TEST_QUEUE@.started'
    for _ in {1..500}; do
      [ -e '@TEST_QUEUE@.release' ] && break
      sleep 0.02
    done ;;
  *SLOW*) sleep 1 ;;
esac
case "$*" in *WRITEFILE*) echo claude > worker.txt ;; esac
printf 'claude %s\n' "$*"
EOF
sed -i "s|@TEST_SETTINGS@|$T/claude-settings.json|g" "$T/bin/claude"
sed -i "s|@TEST_QUEUE@|$T/claude-queue|g" "$T/bin/claude"
chmod +x "$T/bin/claude"
export AI_CLAUDE_WORKERS=2
newrun claude-workers
printf 'w1=auto\nw2=auto\ncodex=auto\n' > "$R/team.env"
ai-task w1 test >/dev/null 2>&1; check "worker model required" "$?" 2
for model in fable invalid; do
  ai-task --model "$model" w1 test >/dev/null 2>&1; check "worker rejects $model" "$?" 2
done
ai-task --model sonnet codex test >/dev/null 2>"$T/model-codex.err"; rc=$?
check "codex rejects model" "$rc:$(grep -c -- '--model is only for Claude workers' "$T/model-codex.err")" "2:1"
AI_CLAUDE_WORKERS=0 ai-task --model haiku w1 test >/dev/null 2>&1; check "disabled workers" "$?" 2
export AI_TEST_CLAUDE_SETTINGS="$T/claude-settings.json"
export AI_SANDBOX_DENY_EXTRA=$'/tmp/extra secret\n~/extra-token*'
ai-task --model haiku w1 test >/dev/null; check "worker no AI_RUN" "$?" 0
check_claude_settings() {
  python3 - "$AI_TEST_CLAUDE_SETTINGS" "$REPO/share/sandbox-deny.txt" "$1" <<'PYDENY'
import json
import os
import sys
with open(sys.argv[1]) as source:
    settings = json.load(source)
with open(sys.argv[2]) as source:
    paths = [line.strip().replace("{uid}", str(os.getuid())) for line in source if line.strip() and not line.startswith("#")]
required = {
    "~/.ssh", "~/.git-credentials", "~/.gitea-token*", "~/.netrc", "~/.aws",
    "~/.config/gh", "~/.codex", "~/.claude/.credentials.json", "~/.gnupg",
    "~/.env*", "~/**/.env*",
}
assert required <= set(paths), required - set(paths)
paths += ["/tmp/extra secret", "~/extra-token*"]
rules = settings["permissions"]["deny"]
for path in paths:
    pattern = path if path.startswith("~/") else "/" + path
    assert f"Read({pattern})" in rules, path
    assert f"Read({pattern.rstrip('/')}/**)" in rules, path
if sys.argv[3] == "write":
    sandbox = settings["sandbox"]
    assert set(paths) <= set(sandbox["filesystem"]["denyRead"])
    assert sandbox["network"]["allowAllUnixSockets"] is True
    assert sandbox["enabled"] and sandbox["failIfUnavailable"]
    assert sandbox["allowUnsandboxedCommands"] is False
else:
    assert "sandbox" not in settings
PYDENY
}
check_claude_settings read
check "worker read denies secrets + extra (Read/Grep/Glob)" "$?" 0
check "worker model log" "$(grep -c '^MODEL: haiku' "$R/w1.log")" 1
ai-task --continue --model sonnet w1 test > "$T/claude-cont"
check "worker resume" "$(grep -c -- "--resume $(cat "$R/w1.session")" "$R/w1.last.md")" 1
ai-task --bg --model haiku w2 test >/dev/null
ai-wait all w2 >/dev/null; check "worker background wait" "$?" 0
ai-verdict w1 1 confirmed ok >/dev/null
check "worker model stats" "$(ai-stats proj | grep -c 'w1/haiku')" 1
ai-task --write --model sonnet w1 WRITEFILE >/dev/null
check_claude_settings write
check "worker write sandbox unix sockets + denies + extra" "$?" 0
unset AI_TEST_CLAUDE_SETTINGS AI_SANDBOX_DENY_EXTRA
check "worker write patch" "$(grep -c '^+claude' "$R/patches/w1-3.diff")" 1
check "worker write branch" "$(git -C "$AI_PROJECT" branch --list 'ai/claude-workers/w1-3' | wc -l)" 1
check "worker project unchanged" "$(git -C "$AI_PROJECT" status --porcelain)" "$before"
# Start markers prove overlap, independent of machine speed.
ai-task --model haiku w1 SLOW >/dev/null & p1=$!
ai-task --model haiku w2 SLOW >/dev/null & p2=$!
for _ in {1..50}; do [ "$(cat "$R/w2.status" 2>/dev/null)" = running ] && [ "$(cat "$R/w1.status")" = running ] && break; sleep 0.02; done
check "different workers overlap" "$(cat "$R/w1.status"):$(cat "$R/w2.status")" running:running
wait "$p1"; wait "$p2"
newrun claude-worker-queue
printf 'w1=auto\n' >> "$R/team.env"
ai-task --model haiku w1 QUEUE_FIRST >/dev/null & p1=$!
for _ in {1..500}; do [ -e "$T/claude-queue.started" ] && break; sleep 0.02; done
check "same worker first task started" "$([ -e "$T/claude-queue.started" ] && echo yes)" yes
ai-task --model haiku w1 SLOW >/dev/null & p2=$!
for _ in {1..500}; do grep -q 'new task queued' "$R/w1.log" 2>/dev/null && break; sleep 0.02; done
check "same worker queues" "$(grep -c 'new task queued' "$R/w1.log")" 1
touch "$T/claude-queue.release"
wait "$p1"; wait "$p2"

echo "worker mode"
sed -n '/^# --- helper mode:/,/^# --- 4\. brief:/p' "$REPO/bin/ai-team" > "$T/helper-mode.sh"
check "non-tty defaults to sandbox" "$(env -u AI_SANDBOX bash -c '. "$1"; echo "$AI_SANDBOX"' _ "$T/helper-mode.sh" </dev/null | tail -1)" 1
for mode in 0 1; do
  check "environment mode $mode respected" "$(AI_SANDBOX=$mode bash -c '. "$1"; echo "$AI_SANDBOX"' _ "$T/helper-mode.sh" </dev/null | tail -1)" "$mode"
done
# Drive the actual selector through a PTY, then execute its production persistence line.
sed -n '/^printf .*AI_SANDBOX=%s/p' "$REPO/bin/ai-team" >> "$T/helper-mode.sh"
for choice in enter f s; do
  case "$choice" in enter) expected=1; key='' ;; f) expected=0; key=f ;; s) expected=1; key=s ;; esac
  result=$(env -u AI_SANDBOX python3 - "$T/helper-mode.sh" "$T" "$key" <<'PYMODE'
import os
import subprocess
import sys
master, slave = os.openpty()
env = dict(os.environ, run=sys.argv[2])
process = subprocess.Popen(["bash", sys.argv[1]], stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
os.close(slave)
os.write(master, (sys.argv[3] + "\n").encode())
stdout, stderr = process.communicate(timeout=5)
os.close(master)
if process.returncode:
    raise SystemExit(stderr.decode())
with open(sys.argv[2] + "/team.env") as source:
    print(source.read().strip())
PYMODE
)
  check "wizard $choice persists chosen mode" "$result" "AI_SANDBOX=$expected"
done
for file in "$REPO"/share/roles/*.md; do
  check "initiative rule $(basename "$file")" "$(grep -c '^If you see a better approach' "$file")" 1
done

AI_SANDBOX=2 "$REPO/bin/ai-team" "$T" >"$T/invalid-sandbox" 2>&1
check "team rejects invalid sandbox at startup" "$?" 2
grep -Fq "AI_SANDBOX must be 0 or 1" "$T/invalid-sandbox"
check "team explains invalid sandbox" "$?" 0

echo "specialties"
newrun specialties
printf 'codex=auto\n' >> "$R/team.env"
# Render the production prompt block without starting a tmux server.
printf '%s\n' '. "$BIN/../share/config.sh"' 'mapfile -d "" -t ROLE_FILES < <(ai_role_files)' > "$T/render-prompt.sh"
sed -n '/^role_slugs=""/,/^EOF$/p' "$REPO/bin/ai-team" >> "$T/render-prompt.sh"
printf 'test brief\n' > "$R/brief.md"
BIN="$REPO/bin" run="$R" name=proj project="$REPO" team_lines='- codex: auto' bash "$T/render-prompt.sh"
grep -Fq -- "sandbox mode: --write only for codex and Claude workers" "$R/orchestrator.md"
check "sandbox write scope in prompt" "$?" 0
check "sandbox mode in prompt" "$(grep -c '^Workers run: sandboxed: no MCP, browser, network$' "$R/orchestrator.md")" 1
AI_SANDBOX=0 BIN="$REPO/bin" run="$R" name=proj project="$REPO" team_lines='- codex: auto' bash "$T/render-prompt.sh"
check "free mode in prompt" "$(grep -c '^Workers run: free$' "$R/orchestrator.md")" 1
check "orchestrator weighs advice" "$(grep -c '^Ask workers for their judgment' "$R/orchestrator.md")" 1
check "workers enabled prompt" "$(grep -c 'A model is required:' "$R/orchestrator.md")" 1
# Assert the N=2 contract without depending on another Git branch.
for expected in 'Choose the specialty (--role), agent, and Claude worker model' 'Claude workers w1..wN:' '--write --model <m> wN' '--continue --model <m> wN' 'free mode: --write works for any worker'; do
  grep -Fq -- "$expected" "$R/orchestrator.md"
  check "N=2 prompt contains $expected" "$?" 0
done
grep -Fq 'claude-workers:' "$R/orchestrator.md"
check "N=2 prompt omits worker markers" "$?" 1
(env -u AI_CLAUDE_WORKERS bash -c '. "$1/share/agents.sh"; printf "%s\n" "${AGENTS[*]}"' _ "$REPO") > "$T/default-agents"
check "default registry without variable" "$(cat "$T/default-agents")" "codex agy qwen"
env -u AI_CLAUDE_WORKERS BIN="$REPO/bin" run="$R" name=proj project="$REPO" team_lines='- codex: auto' bash "$T/render-prompt.sh"
check "default prompt without workers" "$(grep -Ec '\<w(1|N)\>|A model is required:' "$R/orchestrator.md")" 0
check "default prompt keeps specialties" "$(grep -c '^## Specialties' "$R/orchestrator.md")" 1
env -u AI_CLAUDE_WORKERS ai-task --model haiku w1 test >/dev/null 2>&1
check "unset workers rejects w1" "$?" 2
check "unset workers preserves historical w1 stats" "$(env -u AI_CLAUDE_WORKERS ai-stats proj | grep -c 'w1/haiku')" 1
# Worker-only history becomes the same fallback as an empty history.
mkdir -p "$T/worker-history/proj/old"
printf '1\tstart\t1\thaiku\n1\tdone\t2\n' > "$T/worker-history/proj/old/w1.tasks"
env -u AI_CLAUDE_WORKERS AI_RUNS_DIR="$T/worker-history" BIN="$REPO/bin" run="$R" name=proj project="$REPO" team_lines='- codex: auto' bash "$T/render-prompt.sh"
check "worker-only history fallback" "$(grep -c '^No previous runs for proj — use the profile\.$' "$R/orchestrator.md")" 1
AI_CLAUDE_WORKERS=0 BIN="$REPO/bin" run="$R" name=proj project="$REPO" team_lines='- codex: auto' bash "$T/render-prompt.sh"
check "zero workers prompt" "$(grep -Ec '\<w(1|N)\>|A model is required:' "$R/orchestrator.md")" 0
env -u AI_CLAUDE_WORKERS python3 - "$REPO/bin/ai-team" <<'PYEXPORT'
from pathlib import Path
import subprocess
import sys
line = next(l for l in Path(sys.argv[1]).read_text().splitlines() if l.startswith("export ") and "AI_PROJECT=" in l)
script = 'q() { printf "%q" "$1"; }; run=/tmp; project=/tmp; BIN=/bin\n'
script += "cat <<EOF\n" + line + "\nEOF\n"
expanded = subprocess.check_output(["env", "-u", "AI_CLAUDE_WORKERS", "bash", "-c", script], text=True)
result = subprocess.check_output(["env", "-i", "PATH=/usr/bin:/bin", "bash", "-c", expanded.strip() + '; printf "%s" "$AI_CLAUDE_WORKERS"'], text=True)
assert result == "0", result
PYEXPORT
check "ai-team exports default zero without variable" "$?" 0
for slug in ux frontend backend tests marketing docs security; do
  file=("$REPO"/share/roles/[0-9][0-9]-"$slug".md)
  label=$(head -1 "${file[0]}")
  body=$(tail -n +3 "${file[0]}")
  ai-task --role "$slug" codex "check the specialty" >/dev/null; rc=$?
  check "--role $slug resolves the bundled label" "$rc:$(cat "$R/codex.role")" "0:$label"
  check "--role $slug passes bundled instructions" "$([[ "$(cat "$R/codex.log")" == *"$body"* ]] && echo yes || echo no)" yes
  check "Generated prompts contain role $slug" "$(grep 'Built-in roles:' "$R/orchestrator.md" | grep -cw "$slug")" 1
done

# 0.30.0: deterministic tmux stub; no Unix socket or server.
python3 - "$REPO" "$T" <<'PY'
import os, pathlib, pty, subprocess, sys, time
repo, tmp = map(pathlib.Path, sys.argv[1:])
root = tmp / "attention-regression"
root.mkdir()
mock = root / "bin"
mock.mkdir()
run = root / "run"
run.mkdir()
env = dict(os.environ, PATH=f"{mock}:{os.environ['PATH']}", TERM="xterm", TMUX="stub", TMUX_PANE="%1", REG_RUN=str(run))
(mock / "tmux").write_text("""#!/bin/bash
case "$1" in
 show) case "${*: -1}" in @team_pin) cat "$REG_RUN/pin";; @team_attention) echo agy;; esac;;
 display-message) if [[ "$*" == *session_attached* ]]; then v=$(cat "$REG_RUN/visibility"); echo "$v" >> "$REG_RUN/observed"; echo "$v"; else echo "${*: -1}" > "$REG_RUN/message"; fi;;
 set) case "${*: -2:1}" in @team_pin) echo "${*: -1}" > "$REG_RUN/pin";; esac;;
esac
""")
(mock / "tmux").chmod(0o755)
(run / "team.env").write_text("codex=auto\nagy=auto\nw1=auto\n")
for a, state in (("codex", "failed"), ("agy", "done"), ("w1", "stalled")):
    (run / f"{a}.status").write_text(state)
    (run / f"{a}.cur").write_text("1\t1\t0\n")
    (run / f"{a}.log").write_text("")
# Long answer forces +N more lines; acknowledgement must still follow the draw.
(run / "agy.last.md").write_text("answer\n" * 30)
stamp = subprocess.check_output(["stat", "-c", "%.9Y", run / "agy.status"], text=True).strip()
(run / "agy.1.seen").write_text(stamp)
subprocess.run([repo / "bin/ai-pane", "--attention", run, "@1"], env=env, check=True)
assert (run / "pin").read_text().strip() == "codex", "seen last must restart at failed"
bar = subprocess.check_output([repo / "bin/ai-pane", "--bar", run, "70", "40"], env=env, text=True)
import re
assert len(re.sub(r"#\[[^]]*\]", "", bar)) <= 30, bar
bar = subprocess.check_output([repo / "bin/ai-pane", "--bar", run, "260"], env=env, text=True)
assert "1 unseen" in bar
# Global binding is conditional; ordinary windows get a message, never a shell command.
binding = next(l for l in (repo / "bin/ai-team").read_text().splitlines() if l.startswith("tmux bind-key u "))
args = subprocess.check_output(["bash", "-c", 'tmux() { printf "%s\\n" "$@"; }; ' + binding], text=True).splitlines()
assert args[:5] == ["bind-key", "u", "if-shell", "-F", "#{@team_jump}"], args
assert args[-1] == "display-message 'Window has no team'", args
assert "$agent.pane" not in (repo / "bin/ai-task").read_text()
# Intercept rename: complete temporary must exist before destination is replaced.
(mock / "mv").write_text("""#!/bin/bash
src="${*: -2:1}"
shopt -s nullglob
temporaries=("$REG_RUN"/.seen.*)
[ "${#temporaries[@]}" -eq 1 ] || { echo 'stale acknowledgement temporary' >&2; exit 98; }
grep -qE '^[0-9]+[.][0-9]{9}$' "$src" || exit 99
echo rename >> "$REG_RUN/renames"
if [ -e "$REG_RUN/fail-rename" ]; then
  rm "$REG_RUN/fail-rename"
  echo 'injected rename failure' >&2
  exit 1
fi
exec /bin/mv "$@"
""")
(mock / "mv").chmod(0o755)
(run / "pin").write_text("agy")
(run / "agy.1.seen").unlink()
master, slave = pty.openpty()
# Drain terminal output so redraws cannot block on PTY buffer capacity.
import threading
def drain():
    try:
        while os.read(master, 65536):
            pass
    except OSError:
        pass
threading.Thread(target=drain, daemon=True).start()
errors = (run / "pane.stderr").open("w+")
proc = subprocess.Popen([repo / "bin/ai-pane", "--detail", run], env=env, stdout=slave, stderr=errors, start_new_session=True)
os.close(slave)
def wait_for(predicate, label, child=None, stderr=None):
    child = proc if child is None else child
    stderr = errors if stderr is None else stderr
    deadline = time.monotonic() + 6
    while True:
        status = child.poll()
        stderr.flush(); stderr.seek(0)
        diagnostic = f"{label}: status={status}, stderr={stderr.read()!r}"
        assert status is None, diagnostic
        if predicate(): return
        assert time.monotonic() < deadline, "timeout: " + diagnostic
        time.sleep(.05)
def wait_seen(expected):
    seen = run / "agy.1.seen"
    wait_for(lambda: seen.exists() and seen.read_text() == expected + "\n", "exact acknowledgement")
def observe(visibility):
    (run / "observed").write_text("")
    (run / "visibility").write_text(visibility)
    # Two observations prove the preceding frame finished before the assertion.
    wait_for(lambda: (run / "observed").read_text().splitlines().count(visibility) >= 2,
             "visibility " + visibility)
try:
    for visibility in ("0 1 0 1", "1 0 0 1", "1 1 1 0"):
        observe(visibility)
        assert not (run / "agy.1.seen").exists(), visibility
    (run / "detach.json").write_text("{}")
    observe("1 1 0 0")
    assert not (run / "agy.1.seen").exists(), "detached frame acknowledged"
    (run / "detach.json").unlink()
    wait_seen(stamp)
    assert not list(run.glob(".seen.*")), "atomic temporary left over"
    observe("1 1 0 0")
    (run / "fail-rename").touch()
    (run / "agy.1.seen").write_text("corrupt")
    wait_for(lambda: not (run / "fail-rename").exists(), "rename failure")
    # The next visibility query cannot occur until failure cleanup finishes.
    observe("1 1 0 0")
    wait_seen(stamp)
    assert not list(run.glob(".seen.*")), "failed rename temporary left over"
    assert (run / "renames").read_text().count("rename") >= 3
    # An exited child must fail immediately and preserve status and stderr.
    with (run / "child.stderr").open("w+") as child_errors:
        child = subprocess.Popen(["bash", "-c", "sleep .1; echo child-failed >&2; exit 23"], stderr=child_errors)
        started = time.monotonic()
        try:
            wait_for(lambda: False, "child exit", child, child_errors)
        except AssertionError as error:
            assert "status=23" in str(error) and "child-failed" in str(error), error
            assert time.monotonic() - started < 1
        else:
            raise AssertionError("exited child was ignored")
finally:
    import signal
    if proc.poll() is None: os.killpg(proc.pid, signal.SIGTERM)
    proc.wait(timeout=5)
    errors.close()
    os.close(master)
# TZ does not change the completion identity.
env["TZ"] = "Pacific/Honolulu"
bar = subprocess.check_output([repo / "bin/ai-pane", "--bar", run, "260"], env=env, text=True)
assert "1 unseen" in bar, bar  # codex only; agy remains seen
# No attention: exact message, unchanged pin.
(run / "codex.status").write_text("idle")
(run / "w1.status").write_text("idle")
subprocess.run([repo / "bin/ai-pane", "--attention", run, "@1"], env=env, check=True)
assert (run / "message").read_text().strip() == "No agent needs attention"
assert (run / "pin").read_text().strip() == "agy"
# Execute the generated export line with a clean environment, as tmux would.
line = next(l for l in (repo / "bin/ai-team").read_text().splitlines() if l.startswith("export ") and "AI_PROJECT=" in l)
script = 'q() { printf "%q" "$1"; }; run=/tmp; project=/tmp; BIN=/bin; AI_CLAUDE_WORKERS=4\n'
script += "line=$(cat <<'EOF'\n" + line + "\nEOF\n)\neval \"expanded=\\\"$line\\\"\"\nprintf '%s\\n' \"$expanded\""
export_line = subprocess.check_output(["bash", "-c", script], text=True).strip()
result = subprocess.check_output(["env", "-i", "PATH=/usr/bin:/bin", "bash", "-c", export_line + "; printf '%s' \"$AI_CLAUDE_WORKERS\""], text=True)
assert result == "4", result
# ai-stats skips malformed numeric and UTF-8 rows, preserving valid data.
stats = root / "stats/proj/run"
stats.mkdir(parents=True)
(stats / "w1.tasks").write_bytes(b"bad\tstart\t1\thaiku\n\xff\tstart\t1\thaiku\n1\tstart\t1\thaiku\n1\tdone\t2\n")
result = subprocess.run([repo / "bin/ai-stats", "proj"], env=dict(env, AI_RUNS_DIR=str(root / "stats")), text=True, capture_output=True)
assert result.returncode == 0, result.stderr
assert result.stderr.count("corrupt row ignored") == 2, result.stderr
assert re.search(r"w1/haiku\s+1\s+0", result.stdout), result.stdout
# CRLF rows preserve the model and its completed task outcome.
(stats / "w1.tasks").write_bytes(b"1\tstart\t1\tsonnet\r\n1\tdone\t2\r\n")
result = subprocess.run([repo / "bin/ai-stats", "proj"], env=dict(env, AI_RUNS_DIR=str(root / "stats")), text=True, capture_output=True)
assert result.returncode == 0, result.stderr
assert not result.stderr, result.stderr
assert re.search(r"w1/sonnet\s+1\s+0", result.stdout), result.stdout
print("attention/width/visibility/atomic/corrupt/TZ/workers/stats: OK")
PY
check "0.30.0 regressions without a tmux server" "$?" 0

python3 "$REPO/tests/test-attention.py"
check "attention display + layout geometry regressions" "$?" 0

python3 -I "$REPO/tests/test-phases.py"
check "visible phases: 9 regression tests" "$?" 0

echo; echo "  $pass ok, $fail failed"
[ "$fail" -eq 0 ]
