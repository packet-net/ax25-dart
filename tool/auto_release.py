#!/usr/bin/env python3
"""Release packages whose dependency constraints moved in a green upgrade commit.

Reads the pubspec.yaml before and after the commit. A package is released only
when one of its declared dependency constraints changed; lockfile-only updates
release nothing. With --dry-run it prints the plan and changes nothing.
"""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

PACKAGES = (
    ("ax25", "packages/ax25", ("ax25sdl", "modem_host")),
    ("ax25_ble", "packages/ax25_ble", ("modem_host",)),
)
NEVER_AUTO_RELEASED = ("modem_host",)
# First versions were published by hand on 2026-12-16 without tags; see docs/publishing.md.
MANUALLY_PUBLISHED = {
    "ax25": "0.1.0",
    "ax25_ble": "0.1.0",
}


class ReleaseFailure(RuntimeError):
    def __init__(self, tag, message):
        super().__init__(message)
        self.tag = tag


def git(repo, *args, check=True):
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if check and result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        raise RuntimeError(f"git {' '.join(args)} failed: {detail}")
    return result


def resolve_commit(repo, ref):
    result = git(repo, "rev-parse", "--verify", f"{ref}^{{commit}}", check=False)
    if result.returncode != 0:
        raise RuntimeError(f"cannot resolve commit {ref}")
    return result.stdout.strip()


def file_at(repo, rev, path):
    result = git(repo, "show", f"{rev}:{path}", check=False)
    if result.returncode != 0:
        return None
    return result.stdout


def pubspec_version(text):
    match = re.search(r"(?m)^version:[ \t]*([^\s#]+)", text or "")
    if not match:
        raise RuntimeError("no version in pubspec.yaml")
    return match.group(1)


def dependency_constraints(text, names):
    found = {}
    in_dependencies = False
    entry_indent = None
    for line in (text or "").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if not line[0].isspace():
            in_dependencies = stripped.split("#", 1)[0].strip() == "dependencies:"
            entry_indent = None
            continue
        if not in_dependencies:
            continue
        indent = len(line) - len(line.lstrip(" "))
        if entry_indent is None:
            entry_indent = indent
        if indent != entry_indent:
            continue
        match = re.match(r"([A-Za-z0-9_]+):[ \t]*(.*?)[ \t]*(?:#.*)?$", stripped)
        if match and match.group(1) in names:
            found[match.group(1)] = match.group(2).strip()
    return found


def constraint_version(constraint):
    if not constraint:
        return None
    match = re.search(r"(\d+)\.(\d+)\.(\d+)", constraint)
    if not match:
        return None
    return tuple(int(part) for part in match.groups())


def parse_version(version):
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:[-+].*)?", version)
    if not match:
        raise RuntimeError(f"unsupported package version {version}")
    return tuple(int(part) for part in match.groups())


def bump_version(version, kind):
    major, minor, patch = parse_version(version)
    if kind == "minor":
        return f"{major}.{minor + 1}.0"
    return f"{major}.{minor}.{patch + 1}"


def move_reason(dependency, before, after):
    old_version = constraint_version(before)
    new_version = constraint_version(after)
    if old_version is None or new_version is None:
        return f"{dependency} constraint moved {before} -> {after}"
    if old_version[0] != new_version[0]:
        return f"{dependency} constraint moved {before} -> {after} across a major version"
    if old_version[:2] != new_version[:2]:
        if old_version[0] == 0:
            return f"{dependency} constraint moved {before} -> {after} across a 0.x minor"
        return f"{dependency} constraint moved {before} -> {after} across a minor version"
    return f"{dependency} constraint moved {before} -> {after} within the same minor version"


def crosses_minor(before, after):
    old_version = constraint_version(before)
    new_version = constraint_version(after)
    if old_version is None or new_version is None:
        return False
    return old_version[:2] != new_version[:2]


def changelog_bullet(dependency, before, after):
    if before is None:
        return f"- Add {dependency} constraint {after}."
    if after is None:
        return f"- Remove {dependency} constraint (was {before})."
    return f"- Update {dependency} constraint from {before} to {after}."


def remote_tag_exists(repo, tag):
    result = git(repo, "ls-remote", "--tags", "origin", f"refs/tags/{tag}", check=False)
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        raise RuntimeError(f"cannot check remote tag {tag}: {detail}")
    return bool(result.stdout.strip())


def build_plan(repo, base, head):
    plans = []
    skipped = []
    failures = []
    for package, package_dir, dependencies in PACKAGES:
        pubspec_path = f"{package_dir}/pubspec.yaml"
        old_text = file_at(repo, base, pubspec_path)
        new_text = file_at(repo, head, pubspec_path)
        if new_text is None:
            skipped.append((package, None, f"{pubspec_path} missing at head"))
            continue
        current_version = pubspec_version(new_text)
        old_constraints = dependency_constraints(old_text, dependencies)
        new_constraints = dependency_constraints(new_text, dependencies)
        moves = []
        for dependency in dependencies:
            before = old_constraints.get(dependency)
            after = new_constraints.get(dependency)
            if before != after:
                moves.append((dependency, before, after))
        if not moves:
            reason = ", ".join(
                f"{dependency} constraint unchanged ({new_constraints.get(dependency) or 'missing'})"
                for dependency in dependencies
            )
            skipped.append((package, current_version, reason))
            continue
        current_tag = f"{package}-v{current_version}"
        if not remote_tag_exists(repo, current_tag) and current_version != MANUALLY_PUBLISHED.get(package):
            failures.append(
                {
                    "tag": current_tag,
                    "message": (
                        f"current pubspec version {current_version} has no tag; "
                        "tag that version or fix pubspec.yaml before releasing again"
                    ),
                }
            )
            continue
        kind = "minor" if any(crosses_minor(before, after) for _, before, after in moves) else "patch"
        new_version = bump_version(current_version, kind)
        plans.append(
            {
                "package": package,
                "package_dir": package_dir,
                "current_version": current_version,
                "new_version": new_version,
                "kind": kind,
                "tag": f"{package}-v{new_version}",
                "moves": moves,
                "reason": "; ".join(move_reason(*move) for move in moves),
                "changelog_bullets": [changelog_bullet(*move) for move in moves],
            }
        )
    for package in NEVER_AUTO_RELEASED:
        skipped.append((package, None, "never auto-released here"))
    return plans, skipped, failures


def print_plan(plans, skipped, failures):
    for item in plans:
        print(
            f"release {item['package']} {item['current_version']} -> {item['new_version']} "
            f"({item['kind']}): {item['reason']}"
        )
        print(f"  tag {item['tag']}")
        for bullet in item["changelog_bullets"]:
            print(f"  changelog: {bullet}")
    for failure in failures:
        print(f"fail {failure['tag']}: {failure['message']}")
    for package, version, reason in skipped:
        prefix = f"skip {package}"
        if version:
            prefix += f" {version}"
        print(f"{prefix}: {reason}")
    if not plans:
        print("no releases")


def update_pubspec_version(text, new_version):
    lines = text.splitlines(keepends=True)
    for index, line in enumerate(lines):
        if line.startswith("version:"):
            newline = "\n" if line.endswith("\n") else ""
            lines[index] = f"version: {new_version}{newline}"
            return "".join(lines)
    raise RuntimeError("no version line in pubspec.yaml")


def write_changelog(path, new_version, bullets):
    existing = path.read_text() if path.exists() else ""
    entry = f"## {new_version}\n\n" + "\n".join(bullets) + "\n\n"
    path.write_text(entry + existing)


def is_non_fast_forward(detail):
    text = detail.lower()
    markers = (
        "non-fast-forward",
        "fetch first",
        "tip of your current branch is behind",
        "pushed branch tip is behind",
    )
    return any(marker in text for marker in markers)


def push_with_retry(root, tag):
    args = ("push", "--atomic", "origin", "HEAD:main", f"refs/tags/{tag}")
    result = git(root, *args, check=False)
    if result.returncode == 0:
        return
    detail = (result.stderr or result.stdout).strip() or result.stdout.strip()
    if not is_non_fast_forward(detail):
        raise RuntimeError(f"git push failed: {detail}")
    pull = git(root, "pull", "--rebase", "origin", "main", check=False)
    if pull.returncode != 0:
        pull_detail = (pull.stderr or pull.stdout).strip() or pull.stdout.strip()
        raise RuntimeError(f"git pull --rebase failed after rejected push: {pull_detail}")
    git(root, "tag", "-f", tag, "HEAD")
    retry = git(root, *args, check=False)
    if retry.returncode != 0:
        retry_detail = (retry.stderr or retry.stdout).strip() or retry.stdout.strip()
        raise RuntimeError(f"git push failed after rebase retry: {retry_detail}")


def apply_plan(repo, plans, released_tags):
    root = Path(repo)
    for item in plans:
        tag = item["tag"]
        try:
            if remote_tag_exists(root, tag):
                raise ReleaseFailure(tag, f"tag {tag} already exists on origin")
            local = git(root, "rev-parse", "-q", "--verify", f"refs/tags/{tag}", check=False)
            if local.returncode == 0:
                raise ReleaseFailure(tag, f"tag {tag} already exists locally")
        except ReleaseFailure:
            raise
        except RuntimeError as error:
            raise ReleaseFailure(tag, str(error)) from error
    for item in plans:
        tag = item["tag"]
        try:
            package_dir = root / item["package_dir"]
            pubspec = package_dir / "pubspec.yaml"
            changelog = package_dir / "CHANGELOG.md"
            pubspec.write_text(update_pubspec_version(pubspec.read_text(), item["new_version"]))
            write_changelog(changelog, item["new_version"], item["changelog_bullets"])
            git(root, "add", str(pubspec.relative_to(root)), str(changelog.relative_to(root)))
            subject = f"Release {item['package']} {item['new_version']}."
            body = "\n".join(item["changelog_bullets"])
            git(root, "commit", "-m", subject, "-m", body)
            git(root, "tag", tag)
            push_with_retry(root, tag)
        except ReleaseFailure:
            raise
        except RuntimeError as error:
            raise ReleaseFailure(tag, str(error)) from error
        released_tags.append(tag)
        print(f"released {item['package']} {item['new_version']} as {tag}")


def write_state(state_dir, failures, released_tags):
    state = Path(state_dir)
    state.mkdir(parents=True, exist_ok=True)
    (state / "release_failures.json").write_text(json.dumps(failures, indent=2) + "\n")
    (state / "released_tags.json").write_text(json.dumps(released_tags, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=".")
    parser.add_argument("--base", help="commit before the change (default HEAD^)")
    parser.add_argument("--head", default="HEAD", help="commit after the change (default HEAD)")
    parser.add_argument("--state-dir", help="directory for release failure and success state files")
    parser.add_argument("--dry-run", action="store_true", help="print the plan without changing anything")
    args = parser.parse_args()

    try:
        repo = Path(args.repo)
        base = resolve_commit(repo, args.base or "HEAD^")
        head = resolve_commit(repo, args.head)
        plans, skipped, failures = build_plan(repo, base, head)
        print_plan(plans, skipped, failures)
        if args.dry_run:
            print("dry run: no files, commits or tags changed")
            return 0
        released_tags = []
        if plans:
            try:
                apply_plan(repo, plans, released_tags)
            except ReleaseFailure as error:
                failures.append({"tag": error.tag, "message": str(error)})
            except RuntimeError as error:
                failures.append({"tag": plans[0]["tag"], "message": str(error)})
        if args.state_dir:
            write_state(args.state_dir, failures, released_tags)
        if failures:
            for failure in failures:
                print(f"auto_release: {failure['tag']}: {failure['message']}", file=sys.stderr)
            return 1
        return 0
    except RuntimeError as error:
        print(f"auto_release: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
