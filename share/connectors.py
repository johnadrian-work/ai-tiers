"""Run optional connectors without affecting the caller's exit status."""
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import sys


def run(command, env, timeout=20):
    if not command or shutil.which(command[0], path=env.get("PATH", os.defpath)) is None:
        raise ValueError("command is unavailable")
    with subprocess.Popen(command, env=env, start_new_session=True,
                          stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as process:
        try:
            rc = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            raise ValueError("command timed out") from None
        if rc:
            raise ValueError(f"command failed (exit {rc})")


def hook(event, run_dir, project, fields=()):
    try:
        path = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "ai-tiers/hooks" / event
        if not path.is_file() or not os.access(path, os.X_OK):
            return
        env = dict(os.environ, AI_RUN=run_dir, AI_PROJECT_NAME=project)
        if event == "verdict-recorded":
            env.update(zip(("AI_VERDICT_AGENT", "AI_VERDICT_TASK", "AI_VERDICT", "AI_VERDICT_CLAIM", "AI_VERDICT_HOW"), fields))
        run([str(path), run_dir, project, *fields], env)
    except Exception as exc:
        warn(event, exc)


def warn(name, exc):
    print(f"ai-tiers: warning: {name}: {' '.join(str(exc).splitlines())}", file=sys.stderr)


def team_finished(run_dir, project):
    conclusion = Path(run_dir) / "conclusion.md"
    if not conclusion.is_file():
        conclusion = Path(run_dir) / "concluzie.md"  # Legacy runs.
    if os.environ.get("AI_MEMORY_ENABLED", "0") == "1":
        try:
            if not conclusion.is_file() or not conclusion.stat().st_size:
                hook("team-finished", run_dir, project)
                return
            command = shlex.split(os.environ.get("AI_MEMORY_COMMAND", ""))
            if not command:
                raise ValueError("command is unavailable")
            with conclusion.open("rb") as source:
                content = source.read(20000).decode(errors="replace")
            run([*command, "-p", project, "-t", "team,ai-tiers", "-i", "6",
                 f"ai-tiers team · {project} · {Path(run_dir).name} · conclusion\n\n{content}"], dict(os.environ))
            print("ai-tiers: conclusion saved by memory connector", flush=True)
        except Exception as exc:
            warn("memory", exc)
    hook("team-finished", run_dir, project)


if __name__ == "__main__":
    team_finished(*sys.argv[1:3])
