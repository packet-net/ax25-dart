#!/usr/bin/env python3
"""Tests for tool/upgrade_issues.py."""

import re
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import upgrade_issues

FIXTURE = Path(__file__).resolve().parent / "testdata" / "dart_analyze_compile_error.log"


class CompileErrorTest(unittest.TestCase):
    def test_real_analyzer_log_is_compile_error(self):
        lines = FIXTURE.read_text().splitlines()
        self.assertTrue(upgrade_issues.is_compile_error(lines))

    def test_hint_for_real_analyzer_log_after_ax25sdl_move(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            (state / "old_root.lock").write_text(
                'packages:\n  ax25sdl:\n    version: "0.1.0"\n'
            )
            (state / "old_ble.lock").write_text('packages:\n')
            (state / "old_ax25_pubspec.yaml").write_text(
                "dependencies:\n  ax25sdl: ^0.1.0\n"
            )
            (state / "attempt1_ax25_pubspec.yaml").write_text(
                "dependencies:\n  ax25sdl: ^0.2.0\n"
            )
            (state / "latest_ax25sdl").write_text("0.2.0\n")
            lines = FIXTURE.read_text().splitlines()
            hint = upgrade_issues.compile_hint(state, [lines])
            self.assertIsNotNone(hint)
            self.assertIn("new spec vocabulary", hint)

    def test_hint_not_added_for_non_compile_failure(self):
        self.assertFalse(upgrade_issues.is_compile_error(["Test failed: expected 1, got 2"]))


class IssueFlowTest(unittest.TestCase):
    def test_unexpected_failure_prefers_release_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            (state / "commit.log").write_text("commit ok\n")
            (state / "release.log").write_text("auto_release: tag ax25-v0.2.0 already exists\n")
            body = upgrade_issues.make_unexpected_body(
                state, "https://example/run", "green", "success"
            )
        self.assertIn("tag ax25-v0.2.0 already exists", body)
        self.assertNotIn("commit ok", body)

    def test_list_open_issues_paginates(self):
        first = [{"number": n, "title": f"issue {n}"} for n in range(1, 101)]
        second = [{"number": 101, "title": "issue 101"}]
        seen = []

        def fake_api(method, path, payload=None):
            seen.append(path)
            match = re.search(r"[?&]page=(\d+)", path)
            page = int(match.group(1)) if match else 1
            if page == 1:
                return first
            if page == 2:
                return second
            raise AssertionError(path)

        with mock.patch.object(upgrade_issues, "api_request", side_effect=fake_api):
            issues = upgrade_issues.list_open_issues("packet-net/ax25-dart")
        self.assertEqual(len(issues), 101)
        self.assertEqual(len(seen), 2)

    def test_command_blocked_closes_older_same_package_issue(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            (state / "blocked_packages").write_text("ax25sdl 0.3.0\n")
            open_issues = [
                {"number": 1, "title": "ax25sdl 0.2.0 needs work"},
                {"number": 2, "title": "ax25sdl 0.3.0 needs work"},
                {"number": 3, "title": "modem_host 0.2.0 needs work"},
                {"number": 4, "title": "ax25sdl 0.4.0 needs work"},
            ]
            closed = []

            def fake_close(repo, issue, comment):
                closed.append((issue["number"], comment))
                return f"closed issue #{issue['number']}"

            args = mock.Mock(state=str(state), repo="packet-net/ax25-dart", run_url="https://example/run")
            with mock.patch.object(upgrade_issues, "make_blocked_body", return_value="body"), \
                    mock.patch.object(upgrade_issues, "upsert_issue", return_value="updated issue #2"), \
                    mock.patch.object(upgrade_issues, "list_open_issues", return_value=open_issues), \
                    mock.patch.object(upgrade_issues, "close_issue", side_effect=fake_close):
                upgrade_issues.command_blocked(args)
        self.assertEqual([number for number, _ in closed], [1])


if __name__ == "__main__":
    unittest.main()
