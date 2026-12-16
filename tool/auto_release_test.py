#!/usr/bin/env python3
"""Tests for tool/auto_release.py."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().with_name("auto_release.py")


def run(cwd, *args):
    return subprocess.run(
        args,
        cwd=str(cwd),
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )


def git(repo, *args):
    return run(repo, "git", *args)


class SimulatedRepo:
    def __init__(self, directory):
        self.path = Path(directory)
        self.remote = self.path / "remote.git"
        self.repo = self.path / "repo"
        self.repo.mkdir()
        run(self.path, "git", "init", "--bare", "--initial-branch=main", str(self.remote))
        git(self.repo, "init", "--initial-branch=main")
        git(self.repo, "config", "user.name", "Test Bot")
        git(self.repo, "config", "user.email", "bot@example.com")
        git(self.repo, "remote", "add", "origin", str(self.remote))
        self.write(
            "packages/ax25/pubspec.yaml",
            "name: ax25\nversion: 0.1.0\n\ndependencies:\n  ax25sdl: ^0.1.0\n  modem_host: ^0.1.0\n",
        )
        self.write("packages/ax25/CHANGELOG.md", "## 0.1.0\n\n- Initial release.\n")
        self.write(
            "packages/ax25_ble/pubspec.yaml",
            "name: ax25_ble\nversion: 0.1.0\n\ndependencies:\n  modem_host: ^0.1.0\n",
        )
        self.write("packages/ax25_ble/CHANGELOG.md", "## 0.1.0\n\n- Initial release.\n")
        self.write(
            "packages/modem_host/pubspec.yaml",
            "name: modem_host\nversion: 0.1.0\n",
        )
        self.write("packages/modem_host/CHANGELOG.md", "## 0.1.0\n\n- Initial release.\n")
        self.write("pubspec.lock", "packages:\n  ax25sdl:\n    version: \"0.1.0\"\n")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-m", "Initial commit.")
        git(self.repo, "push", "-u", "origin", "main")
        self.base = git(self.repo, "rev-parse", "HEAD").stdout.strip()

    def write(self, relative, content):
        path = self.repo / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def read(self, relative):
        return (self.repo / relative).read_text()

    def commit(self, message):
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-m", message)
        head = git(self.repo, "rev-parse", "HEAD").stdout.strip()
        return self.base, head

    def script(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--repo", str(self.repo), *args],
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )


class DryRunTest(unittest.TestCase):
    def test_minor_dependency_move_plans_minor_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            sim.write(
                "packages/ax25/pubspec.yaml",
                "name: ax25\nversion: 0.1.0\n\ndependencies:\n  ax25sdl: ^0.2.0\n  modem_host: ^0.1.0\n",
            )
            base, head = sim.commit("Automated dependency upgrade.")
            before_pubspec = sim.read("packages/ax25/pubspec.yaml")
            result = sim.script("--dry-run", "--base", base, "--head", head)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("release ax25 0.1.0 -> 0.2.0 (minor)", result.stdout)
            self.assertIn("ax25sdl constraint moved ^0.1.0 -> ^0.2.0 across a 0.x minor", result.stdout)
            self.assertIn("tag ax25-v0.2.0", result.stdout)
            self.assertIn("Update ax25sdl constraint from ^0.1.0 to ^0.2.0.", result.stdout)
            self.assertEqual(sim.read("packages/ax25/pubspec.yaml"), before_pubspec)
            self.assertEqual(git(sim.repo, "status", "--porcelain").stdout, "")
            self.assertEqual(git(sim.repo, "tag").stdout, "")

    def test_lockfile_only_change_plans_no_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            sim.write("pubspec.lock", "packages:\n  ax25sdl:\n    version: \"0.1.1\"\n")
            base, head = sim.commit("Automated dependency upgrade.")
            result = sim.script("--dry-run", "--base", base, "--head", head)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("no releases", result.stdout)
            self.assertNotIn("release ", result.stdout)
            self.assertIn("ax25sdl constraint unchanged (^0.1.0)", result.stdout)

    def test_ax25_ble_dependency_move_plans_release_from_modem_host(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            sim.write(
                "packages/ax25_ble/pubspec.yaml",
                "name: ax25_ble\nversion: 0.1.0\n\ndependencies:\n  modem_host: ^0.2.0\n",
            )
            base, head = sim.commit("Automated dependency upgrade.")
            result = sim.script("--dry-run", "--base", base, "--head", head)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("release ax25_ble 0.1.0 -> 0.2.0 (minor)", result.stdout)
            self.assertIn("tag ax25_ble-v0.2.0", result.stdout)
            self.assertNotIn("release ax25 0.1.0", result.stdout)

    def test_ax25_modem_host_constraint_move_plans_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            sim.write(
                "packages/ax25/pubspec.yaml",
                "name: ax25\nversion: 0.1.0\n\ndependencies:\n  ax25sdl: ^0.1.0\n  modem_host: ^0.2.0\n",
            )
            base, head = sim.commit("Automated dependency upgrade.")
            result = sim.script("--dry-run", "--base", base, "--head", head)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("release ax25 0.1.0 -> 0.2.0 (minor)", result.stdout)
            self.assertIn("modem_host constraint moved ^0.1.0 -> ^0.2.0 across a 0.x minor", result.stdout)

    def test_untagged_current_version_does_not_bump_and_reports_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            git(sim.repo, "tag", "ax25-v0.1.0")
            git(sim.repo, "push", "origin", "ax25-v0.1.0")
            sim.write(
                "packages/ax25/pubspec.yaml",
                "name: ax25\nversion: 0.2.0\n\ndependencies:\n  ax25sdl: ^0.2.0\n  modem_host: ^0.1.0\n",
            )
            base, head = sim.commit("Human bump to 0.2.0 and automated upgrade.")
            state = sim.path / "state"
            dry = sim.script("--dry-run", "--base", base, "--head", head)
            self.assertEqual(dry.returncode, 0, dry.stderr)
            self.assertIn("fail ax25-v0.2.0: current pubspec version 0.2.0 has no tag", dry.stdout)
            self.assertNotIn("release ax25", dry.stdout)
            live = sim.script("--base", base, "--head", head, "--state-dir", str(state))
            self.assertEqual(live.returncode, 1)
            self.assertEqual(
                json.loads((state / "release_failures.json").read_text()),
                [
                    {
                        "tag": "ax25-v0.2.0",
                        "message": (
                            "current pubspec version 0.2.0 has no tag; "
                            "tag that version or fix pubspec.yaml before releasing again"
                        ),
                    }
                ],
            )
            self.assertEqual(
                sim.read("packages/ax25/pubspec.yaml"),
                "name: ax25\nversion: 0.2.0\n\ndependencies:\n  ax25sdl: ^0.2.0\n  modem_host: ^0.1.0\n",
            )
            self.assertEqual(git(sim.repo, "rev-parse", "HEAD").stdout.strip(), head)
            self.assertEqual(
                git(sim.repo, "tag").stdout.split(),
                ["ax25-v0.1.0"],
            )


class ReleaseActionTest(unittest.TestCase):
    def test_patch_move_commits_bumps_tags_and_pushes(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            sim.write(
                "packages/ax25/pubspec.yaml",
                "name: ax25\nversion: 0.1.0\n\ndependencies:\n  ax25sdl: ^0.1.1\n  modem_host: ^0.1.0\n",
            )
            base, head = sim.commit("Automated dependency upgrade.")
            result = sim.script("--base", base, "--head", head)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("released ax25 0.1.1 as ax25-v0.1.1", result.stdout)

            pubspec = sim.read("packages/ax25/pubspec.yaml")
            self.assertIn("version: 0.1.1\n", pubspec)
            changelog = sim.read("packages/ax25/CHANGELOG.md")
            self.assertTrue(
                changelog.startswith("## 0.1.1\n\n- Update ax25sdl constraint from ^0.1.0 to ^0.1.1.\n\n")
            )
            self.assertEqual(
                git(sim.repo, "log", "-1", "--pretty=%s").stdout.strip(),
                "Release ax25 0.1.1.",
            )
            self.assertEqual(
                git(sim.repo, "rev-parse", "ax25-v0.1.1^{commit}").stdout.strip(),
                git(sim.repo, "rev-parse", "HEAD").stdout.strip(),
            )
            remote_main = git(sim.remote, "rev-parse", "refs/heads/main").stdout.strip()
            self.assertEqual(remote_main, git(sim.repo, "rev-parse", "HEAD").stdout.strip())
            remote_tag = git(sim.remote, "rev-parse", "refs/tags/ax25-v0.1.1^{commit}").stdout.strip()
            self.assertEqual(remote_tag, remote_main)

    def test_existing_remote_tag_fails_before_bumping(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            git(sim.repo, "tag", "ax25-v0.2.0")
            git(sim.repo, "push", "origin", "ax25-v0.2.0")
            original = sim.read("packages/ax25/pubspec.yaml")
            sim.write(
                "packages/ax25/pubspec.yaml",
                "name: ax25\nversion: 0.1.0\n\ndependencies:\n  ax25sdl: ^0.2.0\n  modem_host: ^0.1.0\n",
            )
            base, head = sim.commit("Automated dependency upgrade.")
            state = sim.path / "state"
            result = sim.script("--base", base, "--head", head, "--state-dir", str(state))
            self.assertEqual(result.returncode, 1)
            self.assertIn("tag ax25-v0.2.0 already exists on origin", result.stderr)
            failures = json.loads((state / "release_failures.json").read_text())
            self.assertEqual(failures[0]["tag"], "ax25-v0.2.0")
            self.assertIn("already exists on origin", failures[0]["message"])
            self.assertEqual(sim.read("packages/ax25/pubspec.yaml"), "name: ax25\nversion: 0.1.0\n\ndependencies:\n  ax25sdl: ^0.2.0\n  modem_host: ^0.1.0\n")
            self.assertNotEqual(sim.read("packages/ax25/pubspec.yaml"), original)
            self.assertEqual(git(sim.repo, "rev-parse", "HEAD").stdout.strip(), head)

    def test_non_fast_forward_push_rebases_and_retries_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            sim = SimulatedRepo(tmp)
            sim.write(
                "packages/ax25/pubspec.yaml",
                "name: ax25\nversion: 0.1.0\n\ndependencies:\n  ax25sdl: ^0.2.0\n  modem_host: ^0.1.0\n",
            )
            base, head = sim.commit("Automated dependency upgrade.")
            git(sim.repo, "push", "origin", "HEAD:main")
            other = sim.path / "other"
            run(sim.path, "git", "clone", str(sim.remote), str(other))
            git(other, "config", "user.name", "Other Bot")
            git(other, "config", "user.email", "other@example.com")
            (other / "OTHER.txt").write_text("other change\n")
            git(other, "add", "OTHER.txt")
            git(other, "commit", "-m", "Concurrent change on main.")
            git(other, "push", "origin", "main")
            state = sim.path / "state"
            result = sim.script("--base", base, "--head", head, "--state-dir", str(state))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("released ax25 0.2.0 as ax25-v0.2.0", result.stdout)
            self.assertEqual(json.loads((state / "released_tags.json").read_text()), ["ax25-v0.2.0"])
            self.equal = None
            self.assertEqual(
                git(sim.remote, "show", "main:OTHER.txt").stdout,
                "other change\n",
            )
            self.assertEqual(
                git(sim.remote, "show", "main:packages/ax25/pubspec.yaml").stdout.splitlines()[1],
                "version: 0.2.0",
            )
            self.assertEqual(
                git(sim.remote, "log", "-1", "--pretty=%s", "main").stdout.strip(),
                "Release ax25 0.2.0.",
            )
            remote_main = git(sim.remote, "rev-parse", "refs/heads/main").stdout.strip()
            remote_tag = git(sim.remote, "rev-parse", "refs/tags/ax25-v0.2.0^{commit}").stdout.strip()
            self.assertEqual(remote_tag, remote_main)
            self.assertEqual(git(sim.repo, "rev-parse", "HEAD").stdout.strip(), remote_main)


if __name__ == "__main__":
    unittest.main()
