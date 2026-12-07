"""Configuration and connector regression tests; no external services are used."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("connectors", ROOT / "share/connectors.py")
connectors = importlib.util.module_from_spec(spec)
spec.loader.exec_module(connectors)


class ConfigTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.config = self.home / "ai-tiers/config.toml"
        self.config.parent.mkdir()
        self.env = {"PATH": os.environ["PATH"], "HOME": str(self.home), "XDG_CONFIG_HOME": str(self.home)}

    def load(self, text=None, **env):
        if text is not None:
            self.config.write_text(text)
        return subprocess.run([sys.executable, "-I", str(ROOT / "share/config.py")],
                              env=self.env | env, text=True, capture_output=True)

    def test_projects_root_legacy_fallback(self):
        result = self.load('projects_root = "/configured"\n', CULTERIO_ROOT="/legacy")
        self.assertIn("AI_TIERS_PROJECTS_ROOT=/legacy", result.stdout)
        result = self.load(CULTERIO_ROOT="/legacy", AI_TIERS_PROJECTS_ROOT="/english")
        self.assertIn("AI_TIERS_PROJECTS_ROOT=/english", result.stdout)

    def test_empty_legacy_root_preserves_config(self):
        result = self.load('projects_root = "/configured"\n', CULTERIO_ROOT="")
        self.assertIn("AI_TIERS_PROJECTS_ROOT=/configured", result.stdout)

    def test_legacy_and_english_run_formats(self):
        import json
        run = self.home / "runs/project/old"
        run.mkdir(parents=True)
        (run / "team.env").write_text("codex=auto\n")
        (run / "codex.tasks").write_text("1\tstart\t0\n1\tintrerupt\t1\n2\tstart\t2\n2\tinterrupted\t3\n")
        values = ["confirmat", "respins", "partial", "confirmed", "rejected", "partial"]
        (run / "verdicts.jsonl").write_text("".join(json.dumps(dict(agent="codex", task=1, verdict=v, claim=v)) + "\n" for v in values))
        env = self.env | {"AI_RUNS_DIR": str(self.home / "runs"), "AI_RUN": str(run)}
        result = subprocess.run([str(ROOT / "bin/ai-stats"), "--for-orchestrator", "project"], env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("precision 50% (n=6: 2 conf, 2 rej, 2 part), 2 tasks, 2 failed", result.stdout)
        # Legacy command arguments are accepted, but new records are English.
        result = subprocess.run([str(ROOT / "bin/ai-verdict"), "codex", "2", "confirmat", "new claim"], env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((run / "verdicts.jsonl").read_text().splitlines()[-1])["verdict"], "confirmed")
        # Deduplication also understands a verdict written by an older release.
        result = subprocess.run([str(ROOT / "bin/ai-verdict"), "codex", "1", "confirmed", "confirmat"], env=env, text=True, capture_output=True)
        self.assertIn("already recorded", result.stdout)
        self.assertEqual(len((run / "verdicts.jsonl").read_text().splitlines()), 7)

    def test_conclusion_filename_compatibility(self):
        for filename in ("concluzie.md", "conclusion.md"):
            with self.subTest(filename=filename):
                path = self.home / filename
                path.write_text("verified conclusion")
                with patch.dict(os.environ, self.env | {"AI_MEMORY_ENABLED": "1", "AI_MEMORY_COMMAND": "memory"}, clear=True), patch.object(connectors, "run") as send:
                    connectors.team_finished(str(self.home), "project")
                self.assertIn("verified conclusion", send.call_args.args[0][-1])
                self.assertIn("conclusion", send.call_args.args[0][-1])
                path.unlink()

    def test_legacy_role_aliases(self):
        for old, new in (("cercetare", "research"), ("a-doua-parere", "second-opinion"), ("a doua parere", "second-opinion"), ("verificare", "verification"), ("implementare", "implementation"), ("teste", "tests"), ("securitate", "security")):
            result = subprocess.run(["bash", "-c", '. "$1/share/config.sh"; ai_role_alias "$2"', "_", str(ROOT), old], env=self.env, text=True, capture_output=True)
            self.assertEqual(result.stdout.strip(), new)

    def test_legacy_roles_render_in_english(self):
        run = self.home / "legacy-run"
        run.mkdir()
        for role in ("cercetare", "research"):
            (run / "team.env").write_text(f"codex={role}\n")
            result = subprocess.run(["timeout", "1", str(ROOT / "bin/ai-pane"), "--roster", str(run)],
                                    env=self.env | {"COLUMNS": "120", "LINES": "10", "TERM": "xterm-256color"},
                                    text=True, capture_output=True)
            self.assertEqual(result.returncode, 124, result.stderr)
            self.assertIn("research", result.stdout)
            self.assertNotIn("cercetare", result.stdout)

    def test_theme_aliases(self):
        for old, new in (("poarta", "emerald"), ("vatra", "cobalt"), ("v7", "brass")):
            with self.subTest(alias=old):
                command = ['bash', '-c', '. "$1/share/theme.sh"; printf "%s:%s:%s" "$AI_THEME" "$T_ACC" "$T_GROUND"', '_', str(ROOT)]
                legacy = subprocess.run(command, env=self.env | {"AI_THEME": old}, text=True, capture_output=True)
                canonical = subprocess.run(command, env=self.env | {"AI_THEME": new}, text=True, capture_output=True)
                self.assertEqual(legacy.returncode, 0, legacy.stderr)
                self.assertEqual(legacy.stdout, canonical.stdout)
                self.assertTrue(legacy.stdout.startswith(new + ":"))
                self.assertEqual(legacy.stderr, "")

    def test_missing(self):
        result = self.load()
        self.assertEqual(result.returncode, 0)
        self.assertIn("AI_MEMORY_ENABLED=0", result.stdout)
        self.assertIn("QWEN_LOCAL_URL=''", result.stdout)
        self.assertNotIn("export ", result.stdout)
        self.assertIn("AI_SANDBOX=1", result.stdout)

    def test_valid_and_quoted(self):
        result = self.load('sandbox = false\nprojects_root = "/tmp/a b"\nroles_dir = "/tmp/roles"\n[qwen]\nurl = "http://localhost:8000/v1"\nmodel = "test"\n[memory]\nenabled = true\ncommand = "aix remember"\n')
        self.assertEqual(result.returncode, 0)
        self.assertIn("AI_SANDBOX=0", result.stdout)
        self.assertIn("export AI_TIERS_PROJECTS_ROOT='/tmp/a b'", result.stdout)
        self.assertIn("AI_MEMORY_ENABLED=1", result.stdout)

    def test_invalid(self):
        for text in ['x = [', 'sandbox = 1', 'unknown = true', '[qwen]\nurl = false', 'memory = "bad"', 'roles_dir = "\\u0000"']:
            with self.subTest(text=text):
                result = self.load(text)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(len(result.stderr.splitlines()), 1)
                self.assertEqual(result.stdout, "")

    def test_environment_wins(self):
        result = self.load('sandbox = true\n[qwen]\nmodel = "config"', AI_SANDBOX="0", QWEN_LOCAL_MODEL="env")
        self.assertIn("AI_SANDBOX=0", result.stdout)
        self.assertIn("export QWEN_LOCAL_MODEL=env", result.stdout)

    def test_bash_does_not_execute_config(self):
        marker = self.home / "executed"
        self.load(f'projects_root = "$(touch {marker})"')
        result = subprocess.run(["bash", "-c", f'. "{ROOT}/share/config.sh"; ai_load_config; printf "%s" "$AI_TIERS_PROJECTS_ROOT"'],
                                env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0)
        self.assertFalse(marker.exists())
        self.assertIn("$(touch", result.stdout)

    def test_relative_option_like_roles(self):
        roles = self.home / "-roles"
        roles.mkdir()
        (roles / "extra.md").write_text("Extra\n\nInstructions\n")
        result = subprocess.run(["bash", "-c", f'. "{ROOT}/share/config.sh"; ai_role_files'],
                                cwd=self.home, env=self.env | {"AI_ROLES_DIR": "-roles"}, capture_output=True)
        self.assertIn(str(roles / "extra.md"), result.stdout.decode().split("\0"))

    def test_roles_override(self):
        roles = self.home / "roles"
        roles.mkdir()
        bundled = sorted((ROOT / "share/roles").glob("*.md"))[0]
        (roles / bundled.name).write_text("replacement")
        result = subprocess.run(["bash", "-c", f'. "{ROOT}/share/config.sh"; ai_role_files'],
                                env=self.env | {"AI_ROLES_DIR": str(roles)}, capture_output=True)
        files = result.stdout.decode().split("\0")
        self.assertIn(str(roles / bundled.name), files)
        self.assertNotIn(str(bundled), files)

    def test_nested_config_reads_new_values(self):
        self.load()
        script = f""". "{ROOT}/share/config.sh"; ai_load_config; printf 'projects_root = "/new"\\n' > "$XDG_CONFIG_HOME/ai-tiers/config.toml"; bash -c 'source "{ROOT}/share/config.sh"; ai_load_config; printf "%s" "$AI_TIERS_PROJECTS_ROOT"'"""
        result = subprocess.run(["bash", "-c", script], env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "/new")

    def test_roles_paths_and_symlinks(self):
        roles = self.home / "-roles"
        roles.mkdir()
        outside = self.home / "escape.md"
        outside.write_text("outside")
        (roles / "escape.md").symlink_to(outside)
        (roles / "valid.md").write_text("valid")
        for directory in ("-roles", "", "missing"):
            with self.subTest(directory=directory):
                result = subprocess.run(["bash", "-c", f'. "{ROOT}/share/config.sh"; ai_role_files'],
                                        cwd=self.home, env=self.env | {"AI_ROLES_DIR": directory}, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn(b"escape.md", result.stdout)
                self.assertNotIn(b"/nonexistent/", result.stdout)
                self.assertEqual(b"-roles/valid.md" in result.stdout, directory == "-roles")

    def test_connectors_do_not_read_stdin(self):
        with patch.object(connectors.subprocess, "Popen") as popen:
            popen.return_value.__enter__.return_value.wait.return_value = 0
            connectors.run([sys.executable, "-c", "pass"], self.env)
            self.assertEqual(popen.call_args.kwargs["stdin"], subprocess.DEVNULL)

    def test_unexpected_connector_errors_are_warnings(self):
        self.make_hook("exit 0\n")
        (self.home / "conclusion.md").write_text("conclusion")
        with patch.dict(os.environ, self.env | {"AI_MEMORY_ENABLED": "1", "AI_MEMORY_COMMAND": "memory"}, clear=True), patch.object(connectors, "run", side_effect=RuntimeError("unexpected")), patch.object(connectors, "warn") as warn:
            connectors.hook("team-finished", "run", "project")
            connectors.team_finished(str(self.home), "project")
            self.assertEqual(warn.call_count, 3)

    def test_memory_disabled(self):
        with patch.dict(os.environ, self.env, clear=True), patch.object(connectors, "run") as run:
            (self.home / "conclusion.md").write_text("test conclusion")
            connectors.team_finished(str(self.home), "test")
            run.assert_not_called()

    def test_missing_aix(self):
        (self.home / "conclusion.md").write_text("test conclusion")
        with patch.dict(os.environ, self.env | {"PATH": "", "AI_MEMORY_ENABLED": "1", "AI_MEMORY_COMMAND": "aix remember"}, clear=True), patch.object(connectors, "warn") as warn:
            connectors.team_finished(str(self.home), "test")
            self.assertEqual(warn.call_count, 1)

    def make_hook(self, content):
        hook = self.home / "ai-tiers/hooks/team-finished"
        hook.parent.mkdir(parents=True)
        hook.write_text("#!/bin/sh\n" + content)
        hook.chmod(0o755)
        return hook

    def test_hook_failure(self):
        self.make_hook("echo noisy >&2\nexit 3\n")
        with patch.dict(os.environ, self.env, clear=True), patch.object(connectors, "warn") as warn:
            connectors.hook("team-finished", "run", "project")
            self.assertEqual(warn.call_count, 1)

    def test_hook_timeout(self):
        hook = self.make_hook("sleep 60\n")
        with self.assertRaisesRegex(ValueError, "timed out"):
            connectors.run([str(hook)], self.env, timeout=0.1)

    def test_missing_hook_is_silent(self):
        with patch.dict(os.environ, self.env, clear=True), patch.object(connectors, "run") as run, patch.object(connectors, "warn") as warn:
            connectors.hook("team-finished", "run", "project")
            run.assert_not_called()
            warn.assert_not_called()

    def test_timeout_warns_and_preserves_caller(self):
        self.make_hook("sleep 60\n")
        bounded_run = connectors.run
        with patch.dict(os.environ, self.env, clear=True), patch.object(connectors, "run", side_effect=lambda command, env: bounded_run(command, env, timeout=0.1)), patch.object(connectors, "warn") as warn:
            connectors.hook("team-finished", "run", "project")
            self.assertEqual(warn.call_count, 1)

    def test_verdict_hook_persistence_and_duplicates(self):
        run_dir = self.home / "project/run"
        run_dir.mkdir(parents=True)
        (run_dir / "team.env").write_text("agy=auto\n")
        (run_dir / "agy.tasks").write_text("1\tstart\t12:00\topus\n1\tdone\t12:01\n")
        hook = self.home / "ai-tiers/hooks/verdict-recorded"
        hook.parent.mkdir(parents=True)
        hook.write_text('#!/bin/sh\ntest -s "$AI_RUN/verdicts.jsonl" || exit 9\nprintf "%s\\n" "$@" "$AI_VERDICT_CLAIM" >> "$AI_RUN/hook.args"\nexit 3\n')
        hook.chmod(0o755)
        env = self.env | {"AI_RUN": str(run_dir), "AI_SELF_IMPROVE": "off"}
        command = [str(ROOT / "bin/ai-verdict"), "agy", "1", "rejected", "claim", "checked"]
        first = subprocess.run(command, env=env, text=True, capture_output=True)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(len(first.stderr.splitlines()), 1)
        self.assertEqual((run_dir / "hook.args").read_text().splitlines(),
                         [str(run_dir), "project", "agy", "1", "rejected", "claim", "checked", "claim"])
        duplicate = subprocess.run(command, env=env, text=True, capture_output=True)
        self.assertEqual(duplicate.returncode, 0)
        self.assertEqual(duplicate.stderr, "")
        self.assertEqual(len((run_dir / "hook.args").read_text().splitlines()), 8)

    def test_hook_contract(self):
        output = self.home / "args"
        self.make_hook(f'printf "%s\\n" "$@" "$AI_RUN" "$AI_PROJECT_NAME" > "{output}"\n')
        with patch.dict(os.environ, self.env, clear=True):
            connectors.hook("team-finished", "run dir", "project")
        self.assertEqual(output.read_text().splitlines(), ["run dir", "project", "run dir", "project"])


if __name__ == "__main__":
    unittest.main()
