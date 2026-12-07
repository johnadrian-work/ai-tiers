#!/usr/bin/env -S python3 -I
"""Detached team tasks and consumption of their immutable results."""

import fcntl
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

AGENTS = set(Path(__file__).with_name("agents.tsv").read_text().splitlines())


def read(path, default=""):
    try:
        return path.read_text()
    except OSError:
        return default


def atomic(path, text):
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text)
    tmp.replace(path)


def tmux_owner():
    """Capture both server pid and session id, using the original socket."""
    value = os.environ.get("TMUX", "")
    if not value:
        return None
    socket = value.rsplit(",", 2)[0]
    pane = os.environ.get("TMUX_PANE")
    if not pane:
        raise ValueError("TMUX_PANE missing")
    command = ["tmux", "-S", socket, "display-message", "-p", "-t", pane,
               "#{pid} #{session_id}"]
    result = subprocess.run(command, capture_output=True, text=True, timeout=0.5)
    identity = result.stdout.strip()
    if result.returncode or not re.fullmatch(r"[0-9]+ \$[0-9]+", identity):
        raise ValueError("cannot identify tmux session")
    return socket, identity


def start(agent, command):
    run = Path(os.environ["AI_RUN"]).resolve()
    owner = tmux_owner()
    root = run / "jobs"
    root.mkdir(exist_ok=True)
    job = Path(tempfile.mkdtemp(prefix=agent + ".", dir=root))
    atomic(job / "submitted", str(int(time.time())) + "\n")
    # These descriptors never reference the invoking tool's stdout/stderr pipes.
    with (job / "supervisor.log").open("ab", buffering=0) as output:
        subprocess.Popen(
            [sys.executable, "-I", str(Path(__file__).resolve()), "supervise",
             str(job), *(owner or ("", "")), *command],
            stdin=subprocess.DEVNULL, stdout=output, stderr=output,
            start_new_session=True, close_fds=True,
        )
    # The child has not acquired the agent lock yet; do not guess a task number.
    print(f"started: {agent} (queued)")
    return 0


def kill_session(sid):
    """Include worker/timeout groups created inside ai-task's session."""
    for entry in Path("/proc").glob("[0-9]*"):
        try:
            pid = int(entry.name)
            if os.getsid(pid) == sid:
                os.kill(pid, signal.SIGKILL)
        except OSError:
            pass


def supervise(job, socket, identity, command):
    stopped = False

    def request_stop(_signum, _frame):
        nonlocal stopped
        stopped = True

    for sig in (signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, request_stop)
    env = os.environ.copy()
    env.update(AI_TASK_JOB=str(job), AI_TASK_BG="1")
    process = None
    try:
        with (job / "errors").open("ab", buffering=0) as errors:
            process = subprocess.Popen(
                command, env=env, stdin=subprocess.DEVNULL,
                stdout=errors, stderr=errors, start_new_session=True,
                close_fds=True,
            )
        stage = 0
        next_signal = 0.0
        next_poll = 0.0
        failures = 0
        while process.poll() is None:
            now = time.monotonic()
            if socket and not stopped and now >= next_poll:
                next_poll = now + 1.0
                try:
                    result = subprocess.run(
                        ["tmux", "-S", socket, "display-message", "-p",
                         "-t", identity.split()[1], "#{pid} #{session_id}"],
                        capture_output=True, text=True, timeout=0.5,
                    )
                    failed = (result.returncode != 0 or
                              result.stdout.strip() != identity)
                except (OSError, subprocess.TimeoutExpired):
                    failed = True
                failures = failures + 1 if failed else 0
                stopped = failures >= 3
            if stopped and now >= next_signal:
                try:
                    if stage == 0:
                        process.send_signal(signal.SIGHUP)
                    elif stage == 1:
                        process.send_signal(signal.SIGTERM)
                    else:
                        kill_session(process.pid)
                except OSError:
                    pass
                stage += 1
                next_signal = now + (5.0 if stage == 1 else 2.0)
            time.sleep(0.1)
        result = process.wait()
        result = 128 - result if result < 0 else result
    except OSError as error:
        with (job / "errors").open("a") as errors:
            print(error, file=errors)
        result = 1

    finally:
        if process is not None:
            # A killed ai-task cannot run EXIT. Give its watcher bounded time
            # to reap marked workers and recover a --write patch/worktree.
            if process.returncode is not None and process.returncode < 0:
                deadline = time.monotonic() + 15
                while time.monotonic() < deadline:
                    try:
                        os.killpg(process.pid, 0)
                    except OSError:
                        break
                    time.sleep(0.1)
            kill_session(process.pid)

    # SIGKILL / exec failure cannot run ai-task's EXIT trap.
    if not (job / "rc").exists():
        agent = job.name.split(".", 1)[0]
        number = read(job / "n", "(queued)").strip()
        atomic(job / "result",
               f"=== {agent} · task #{number} · exit {result} ===\n"
               "Task stopped without publishing a response.\n" +
               read(job / "errors"))
        atomic(job / "rc", str(result) + "\n")
    return 0


def wait_tasks(args):
    if not args or args[0] not in {"any", "all"}:
        raise ValueError("usage: ai-wait any|all [--checkin SEC] [agent...]")
    mode = args[0]
    checkin = 180
    chosen = []
    seen_checkin = False
    index = 1
    while index < len(args):
        arg = args[index]
        if arg == "--checkin":
            if (seen_checkin or index + 1 == len(args) or
                    not re.fullmatch(r"[1-9][0-9]*", args[index + 1])):
                raise ValueError("--checkin requires integer seconds > 0")
            checkin = int(args[index + 1])
            seen_checkin = True
            index += 2
        elif arg in AGENTS and arg not in chosen:
            chosen.append(arg)
            index += 1
        else:
            raise ValueError(f"invalid argument: {arg}")

    run = Path(os.environ["AI_RUN"]).resolve()
    team = {line.split("=", 1)[0] for line in
            read(run / "team.env").splitlines() if "=" in line}
    if chosen and not set(chosen) <= team:
        raise ValueError("agent is not in team.env")
    selected = set(chosen) if chosen else team & AGENTS
    # Snapshot: tasks submitted after this invocation belong to the next wait.
    jobs = sorted(
        path for path in (run / "jobs").glob("*")
        if path.is_dir() and path.name.split(".", 1)[0] in selected
        and not (path / "reported").exists()
    )
    if not jobs:
        return 1
    deadline = time.monotonic() + checkin
    reported = 0
    while True:
        pending = []
        read_failed = False
        for job in jobs:
            # Serialize consumers only while delivering one completed result.
            with (job / "report.lock").open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    pending.append(job)
                    continue
                if (job / "reported").exists():
                    continue
                if not (job / "rc").exists():
                    pending.append(job)
                    continue
                try:
                    data = (job / "result").read_bytes()
                except OSError as error:
                    print(f"ai-wait: response is missing or unreadable "
                          f"({job.name}): {error}", file=sys.stderr)
                    read_failed = True
                    continue
                sys.stdout.buffer.write(data)
                if not data.endswith(b"\n"):
                    sys.stdout.buffer.write(b"\n")
                sys.stdout.buffer.flush()
                (job / "reported").touch()
                reported += 1
        if read_failed:
            return 2
        if ((mode == "any" and reported) or not pending or
                time.monotonic() >= deadline):
            for job in pending:
                agent = job.name.split(".", 1)[0]
                number = read(job / "n", "(queued)").strip()
                since = read(job / "started",
                             read(job / "submitted", str(int(time.time()))))
                try:
                    started = int(since.strip())
                except ValueError:
                    started = int(time.time())
                elapsed = max(0, int(time.time()) - started)
                state = read(run / f"{agent}.status").strip()
                # A queued task must not inherit another task's stalled state.
                if not (job / "started").exists() or state != "stalled":
                    state = "running"
                print(f"in progress: {agent} · task #{number} · {elapsed}s · {state}")
            if reported:
                return 0
            return 3 if pending else 1
        time.sleep(0.1)


def main():
    run = os.environ.get("AI_RUN", "")
    if not run or not Path(run).is_dir():
        raise ValueError("AI_RUN missing or not a directory")
    mode, *args = sys.argv[1:]
    if mode == "start":
        return start(args[0], args[1:])
    if mode == "supervise":
        return supervise(Path(args[0]), args[1], args[2], args[3:])
    if mode == "wait":
        return wait_tasks(args)
    raise ValueError("invalid mode")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        print(f"ai-background: {error}", file=sys.stderr)
        sys.exit(2)
