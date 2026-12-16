#!/usr/bin/env python3
"""Create, update and close issues for the dependency upgrade workflow."""

import argparse
import json
import os
import re
import sys
import urllib.request
from pathlib import Path

COMPILE_ERROR_PATTERNS = (
    re.compile(r"(?m)^.*?:\d+:\d+: Error: "),
    re.compile(r"(?m)^\s*error - "),
    re.compile(r"Compilation failed"),
    re.compile(r"Failed to load .*test"),
    re.compile(r"(?m)^Error: "),
    re.compile(r"(?m)^.*?:\d+:\d+: error: "),
)


def lock_versions(path):
    versions = {}
    if not path.exists():
        return versions
    in_packages = False
    current = None
    for line in path.read_text().splitlines():
        if line.startswith("packages:"):
            in_packages = True
            continue
        if in_packages and line.startswith("sdks:"):
            break
        if not in_packages:
            continue
        match = re.match(r"^  ([^ :]+):$", line)
        if match:
            current = match.group(1)
            continue
        if current:
            match = re.match(r"^    version: (.+)$", line)
            if match:
                versions[current] = match.group(1).strip().strip('"')
    return versions


def constraint(path, name):
    if not path.exists():
        return None
    for line in path.read_text().splitlines():
        match = re.match(r"^\s*" + re.escape(name) + r":\s*(.+?)\s*$", line)
        if match:
            return match.group(1)
    return None


def read_optional(path):
    text = path.read_text().strip() if path.exists() else ""
    return text or None


def tail_lines(path, count=50):
    if not path.exists():
        return []
    return path.read_text().splitlines()[-count:]


def fenced(lines):
    safe = [line.replace("```", "~~~") for line in lines] or ["(no log captured)"]
    return ["```", *safe, "```"]


def is_compile_error(lines):
    text = "\n".join(lines)
    return any(pattern.search(text) for pattern in COMPILE_ERROR_PATTERNS)


def changed_versions(old_root, old_ble, root, ble):
    changed = {}
    for old, new in ((old_root, root), (old_ble, ble)):
        for name in sorted(set(old) | set(new)):
            if old.get(name) != new.get(name):
                changed[name] = (old.get(name), new.get(name))
    return changed


def attempt_lines(state, number, old_root, old_ble):
    if number == 1:
        root = lock_versions(state / "attempt1_root.lock")
        ble = lock_versions(state / "attempt1_ble.lock")
        ax25_pubspec = state / "attempt1_ax25_pubspec.yaml"
        ble_pubspec = state / "attempt1_ble_pubspec.yaml"
    else:
        root = lock_versions(state / "attempt2_root.lock")
        ble = lock_versions(state / "attempt2_ble.lock")
        ax25_pubspec = state / "attempt2_ax25_pubspec.yaml"
        ble_pubspec = state / "attempt2_ble_pubspec.yaml"
    if not ax25_pubspec.exists():
        ax25_pubspec = state / "old_ax25_pubspec.yaml"
    if not ble_pubspec.exists():
        ble_pubspec = state / "old_ble_pubspec.yaml"
    changed = changed_versions(old_root, old_ble, root, ble)
    lines = [
        f"- failed step: {read_optional(state / f'attempt{number}_failed') or 'unknown'}",
        f"- newest published: ax25sdl {read_optional(state / 'latest_ax25sdl') or 'unknown'}, "
        f"modem_host {read_optional(state / 'latest_modem_host') or 'unknown'}",
        f"- constraints in packages/ax25: ax25sdl {constraint(ax25_pubspec, 'ax25sdl')}, "
        f"modem_host {constraint(ax25_pubspec, 'modem_host')}",
        f"- constraints in packages/ax25_ble: modem_host {constraint(ble_pubspec, 'modem_host')}",
    ]
    if changed:
        lines.append(
            "- resolved versions: "
            + ", ".join(
                f"{name} {before or 'none'} -> {after or 'none'}"
                for name, (before, after) in sorted(changed.items())
            )
        )
    else:
        lines.append("- resolved versions: unchanged")
    return lines


def ax25sdl_moved(state, old_root, old_ble):
    old = old_root.get("ax25sdl") or old_ble.get("ax25sdl")
    for number in (1, 2):
        resolved = lock_versions(state / f"attempt{number}_root.lock").get("ax25sdl")
        if resolved and resolved != old:
            return True
        pubspec = state / f"attempt{number}_ax25_pubspec.yaml"
        if pubspec.exists():
            old_constraint = constraint(state / "old_ax25_pubspec.yaml", "ax25sdl")
            if constraint(pubspec, "ax25sdl") != old_constraint:
                return True
    latest = read_optional(state / "latest_ax25sdl")
    if latest:
        return latest != old
    return False


def compile_hint(state, logs):
    old_root = lock_versions(state / "old_root.lock")
    old_ble = lock_versions(state / "old_ble.lock")
    if not ax25sdl_moved(state, old_root, old_ble):
        return None
    if any(is_compile_error(log) for log in logs):
        return (
            "A compile error in the link layer after an ax25sdl bump usually means new spec "
            "vocabulary: update the Dart link layer for the new SDL vocabulary."
        )
    return None


def api_request(method, path, payload=None):
    token = os.environ["GITHUB_TOKEN"]
    base = os.environ.get("GITHUB_API_URL", "https://api.github.com").rstrip("/")
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "Content-Type": "application/json",
    }
    data = None if payload is None else json.dumps(payload).encode()
    request = urllib.request.Request(f"{base}{path}", data=data, headers=headers, method=method)
    with urllib.request.urlopen(request) as response:
        return json.load(response)


def list_open_issues(repo):
    issues = []
    page = 1
    while True:
        batch = api_request("GET", f"/repos/{repo}/issues?state=open&per_page=100&page={page}")
        issues.extend(batch)
        if len(batch) < 100:
            return issues
        page += 1


def upsert_issue(repo, title, body):
    existing = [
        issue
        for issue in list_open_issues(repo)
        if issue.get("title") == title and "pull_request" not in issue
    ]
    if existing:
        number = existing[0]["number"]
        api_request("PATCH", f"/repos/{repo}/issues/{number}", {"body": body})
        return f"updated issue #{number}: {title}"
    created = api_request("POST", f"/repos/{repo}/issues", {"title": title, "body": body})
    return f"opened issue #{created['number']}: {title}"


def close_issue(repo, issue, comment):
    number = issue["number"]
    api_request("POST", f"/repos/{repo}/issues/{number}/comments", {"body": comment})
    api_request("PATCH", f"/repos/{repo}/issues/{number}", {"state": "closed"})
    return f"closed issue #{number}: {issue['title']}"


def blocked_packages(state):
    blocked_file = state / "blocked_packages"
    if blocked_file.exists():
        blocked = []
        for line in blocked_file.read_text().splitlines():
            parts = line.split()
            if len(parts) >= 2:
                blocked.append((parts[0], parts[1]))
        return blocked
    old_ax25 = state / "old_ax25_pubspec.yaml"
    old_ble = state / "old_ble_pubspec.yaml"
    attempt1_ax25 = state / "attempt1_ax25_pubspec.yaml"
    attempt1_ble = state / "attempt1_ble_pubspec.yaml"
    moved = []
    if constraint(attempt1_ax25, "ax25sdl") != constraint(old_ax25, "ax25sdl"):
        version = read_optional(state / "latest_ax25sdl") or str(
            constraint(attempt1_ax25, "ax25sdl") or ""
        ).lstrip("^")
        moved.append(("ax25sdl", version))
    if constraint(attempt1_ble, "modem_host") != constraint(old_ble, "modem_host"):
        version = read_optional(state / "latest_modem_host") or str(
            constraint(attempt1_ble, "modem_host") or ""
        ).lstrip("^")
        moved.append(("modem_host", version))
    return moved if len(moved) == 1 else []


def version_key(version):
    return tuple(int(part) for part in re.findall(r"\d+", version))


def make_blocked_body(state, package, version, run_url):
    old_root = lock_versions(state / "old_root.lock")
    old_ble = lock_versions(state / "old_ble.lock")
    log_lines = tail_lines(state / "attempt1.log")
    lines = [
        f"Automated dependency upgrade could not move {package} to {version}.",
        "The within-constraint upgrade passed and its changes, if any, were committed to main.",
        "",
        f"Run: {run_url}",
        "",
        "Attempt 1 (newest published versions):",
        *attempt_lines(state, 1, old_root, old_ble),
        "",
        "Last 50 log lines (attempt 1):",
        *fenced(log_lines),
    ]
    hint = compile_hint(state, [log_lines])
    if hint:
        lines.extend(["", hint])
    return "\n".join(lines) + "\n"


def make_failed_body(state, run_url):
    old_root = lock_versions(state / "old_root.lock")
    old_ble = lock_versions(state / "old_ble.lock")
    log_lines = tail_lines(state / "attempt2.log")
    lines = [
        "Automated dependency upgrade failed.",
        "",
        f"Run: {run_url}",
        "",
        "Attempt 1 (move ax25sdl and ax25_ble modem_host constraints to newest published versions):",
        *attempt_lines(state, 1, old_root, old_ble),
        "",
        "Attempt 2 (within existing constraints):",
        *attempt_lines(state, 2, old_root, old_ble),
        "",
        "Last 50 log lines (attempt 2):",
        *fenced(log_lines),
    ]
    logs = [tail_lines(state / "attempt1.log"), log_lines]
    hint = compile_hint(state, logs)
    if hint:
        lines.extend(["", hint])
    return "\n".join(lines) + "\n"


def release_failure_title(tag):
    return f"Automatic release failed: {tag}"


def make_release_failed_body(failure, run_url, log_lines):
    tag = failure["tag"]
    message = failure.get("message") or "release failed"
    lines = [
        f"Automatic release failed for {tag}.",
        "",
        message,
        "",
        f"Run: {run_url}",
        "",
        "Last 50 log lines:",
        *fenced(log_lines),
    ]
    return "\n".join(lines) + "\n"


def make_unexpected_body(state, run_url, bump_outcome, commit_outcome):
    candidates = [
        state / "release.log",
        state / "commit.log",
        state / "attempt2.log",
        state / "attempt1.log",
    ]
    log_lines = []
    for candidate in candidates:
        if candidate.exists() and candidate.read_text().strip():
            log_lines = tail_lines(candidate)
            break
    lines = [
        "Automated dependency upgrade failed unexpectedly.",
        "",
        f"Run: {run_url}",
        "",
        f"- bump outcome: {bump_outcome or 'unknown'}",
        f"- commit step outcome: {commit_outcome or 'unknown'}",
        "",
        "Last 50 log lines:",
        *fenced(log_lines),
    ]
    return "\n".join(lines) + "\n"


def command_blocked(args):
    state = Path(args.state)
    blocked = blocked_packages(state)
    if not blocked:
        print("no blocked package versions")
        return
    for package, version in blocked:
        title = f"{package} {version} needs work"
        body = make_blocked_body(state, package, version, args.run_url)
        print(upsert_issue(args.repo, title, body))
        pattern = re.compile(r"^" + re.escape(package) + r" (.+) needs work$")
        for issue in list_open_issues(args.repo):
            if "pull_request" in issue:
                continue
            match = pattern.match(issue.get("title", ""))
            if not match:
                continue
            older_version = match.group(1)
            if older_version != version and version_key(older_version) < version_key(version):
                comment = f"Superseded by {package} {version} needs work: {args.run_url}"
                print(close_issue(args.repo, issue, comment))


def command_failed(args):
    state = Path(args.state)
    body = make_failed_body(state, args.run_url)
    print(upsert_issue(args.repo, "Dependency upgrade failing", body))


def command_unexpected(args):
    state = Path(args.state)
    body = make_unexpected_body(
        state, args.run_url, args.bump_outcome, args.commit_outcome
    )
    print(upsert_issue(args.repo, "Dependency upgrade failing", body))


def command_release_failed(args):
    state = Path(args.state)
    failures_path = state / "release_failures.json"
    if not failures_path.exists():
        print("no release failures")
        return
    failures = json.loads(failures_path.read_text())
    if not failures:
        print("no release failures")
        return
    log_lines = tail_lines(state / "release.log")
    for failure in failures:
        tag = failure["tag"]
        title = release_failure_title(tag)
        body = make_release_failed_body(failure, args.run_url, log_lines)
        print(upsert_issue(args.repo, title, body))


def command_release_ok(args):
    state = Path(args.state)
    released_path = state / "released_tags.json"
    if not released_path.exists():
        print("no released tags")
        return
    tags = set(json.loads(released_path.read_text()))
    if not tags:
        print("no released tags")
        return
    prefix = "Automatic release failed: "
    closed = []
    for issue in list_open_issues(args.repo):
        if "pull_request" in issue:
            continue
        title = issue.get("title", "")
        if not title.startswith(prefix):
            continue
        tag = title[len(prefix):]
        if tag in tags:
            closed.append(close_issue(args.repo, issue, f"Released {tag}: {args.run_url}"))
    if closed:
        for line in closed:
            print(line)
    else:
        print("no release failure issues to close")


def command_close(args):
    closed = []
    for issue in list_open_issues(args.repo):
        if "pull_request" in issue:
            continue
        title = issue.get("title", "")
        if title == "Dependency upgrade failing":
            closed.append(close_issue(args.repo, issue, f"Green dependency upgrade run: {args.run_url}"))
        elif args.attempt == "1" and re.match(r"^(ax25sdl|modem_host) .+ needs work$", title):
            closed.append(close_issue(args.repo, issue, f"Fixed by green dependency upgrade run: {args.run_url}"))
    if closed:
        for line in closed:
            print(line)
    else:
        print("no open issues to close")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--state", default=os.environ.get("RUNNER_TEMP", "/tmp") + "/upgrade")
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    parser.add_argument("--run-url", required=True)
    subparsers = parser.add_subparsers(dest="command", required=True)

    subparsers.add_parser("blocked")
    subparsers.add_parser("failed")
    subparsers.add_parser("release-failed")
    subparsers.add_parser("release-ok")

    unexpected = subparsers.add_parser("unexpected")
    unexpected.add_argument("--bump-outcome", default="")
    unexpected.add_argument("--commit-outcome", default="")

    close = subparsers.add_parser("close")
    close.add_argument("--attempt", required=True, choices=("1", "2"))

    args = parser.parse_args()
    if args.command == "blocked":
        command_blocked(args)
    elif args.command == "failed":
        command_failed(args)
    elif args.command == "release-failed":
        command_release_failed(args)
    elif args.command == "release-ok":
        command_release_ok(args)
    elif args.command == "unexpected":
        command_unexpected(args)
    elif args.command == "close":
        command_close(args)


if __name__ == "__main__":
    main()
