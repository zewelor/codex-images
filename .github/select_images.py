"""Plan native checks and releases from Git trees and the public catalog."""

import hashlib
import json
import os
import re
import subprocess

ALL = {"lean", "full", "rea"}
TESTS = {"smoke-test.sh", "entrypoint-test.py"}
# full and rea both copy tools, but rea derives from full-packages, not full.
FULL_REA = {"node", "mise", "go", "docker-cli", "full-packages", "stripped-tools"}
REA = {
    "rea-cli-base",
    "rea-cli",
    "ghidra",
    "ghidra-runtime",
    "ghidra-arm64",
    "ghidra-amd64",
    "decompiler",
    "jadx",
    "qemu-arm",
    "rea",
}


def sections(text):
    # Keep the stage declaration with its body. Unclassified inputs are shared.
    result = {"": []}
    stage = ""
    for line in text.splitlines(keepends=True):
        if re.match(r"^\s*FROM\s", line, re.IGNORECASE):
            match = re.fullmatch(r"FROM .+ AS ([\w-]+)", line.strip())
            if not match or match[1] in result:
                return None
            stage = match[1]
            result[stage] = []
        if not stage and line.startswith(("ARG NODE_TAG=", "ARG GO_TAG=")):
            result.setdefault("tool-tags", []).append(line)
        else:
            result[stage].append(line)
    return result


def affected(before, after):
    old, new = sections(before), sections(after)
    if not old or not new or list(old) != list(new):
        return ALL
    changes = set()
    for stage in old:
        if old[stage] == new[stage]:
            continue
        if stage in REA:
            changes.add("rea")
        elif stage == "full":
            changes.add("full")
        elif stage in FULL_REA or stage == "tool-tags":
            changes.update(("full", "rea"))
        else:
            return ALL
    return changes


def plan(paths, before, after, pins):
    shared = (
        paths
        - TESTS
        - {
            "Dockerfile",
            "README.md",
            "AGENTS.md",
            ".gitignore",
            ".github/renovate.json",
            ".pre-commit-config.yaml",
            ".github/actionlint.yaml",
            "droast.toml",
            "justfile",
            ".github/test_select_images.py",
        }
    )
    release = ALL if shared else affected(before, after)
    release = release.union(drifted(pins, release))
    return (ALL if paths & TESTS else release), release


def git(*args):
    return subprocess.check_output(["git", *args], text=True).rstrip("\n")


def changes(base):
    return set(
        git("diff", "--no-renames", "--name-only", "-z", base, "HEAD").split("\0")
    ) - {""}


def previous(tip):
    message = git("log", "-1", "--format=%s", tip)
    match = re.fullmatch(r"Update image catalog for ([0-9a-f]{40})", message)
    if (
        not match
        or subprocess.run(
            ["git", "merge-base", "--is-ancestor", match[1], "HEAD"], check=False
        ).returncode
    ):
        return None, {}
    entries = json.loads(git("show", tip + ":images.json"))
    repo = os.environ["IMAGE_REPOSITORY"].lower()
    pins = {}
    for entry in entries:
        image = entry["image"]
        if not re.fullmatch(re.escape(repo) + r"@sha256:[0-9a-f]{64}", image):
            return None, {}
        pins[entry["name"]] = image.split("@")[1]
    if pins.keys() != ALL or len(entries) != len(ALL):
        return None, {}
    return match[1], pins


def drifted(pins, release):
    # A previous run may have moved latest before a failed attestation or
    # catalog update, even if its source change has since been reverted.
    for name in pins.keys() - release:
        suffix = "" if name == "lean" else "-" + name
        tag = os.environ["IMAGE_REPOSITORY"] + ":latest" + suffix
        raw = subprocess.check_output(
            ["docker", "buildx", "imagetools", "inspect", "--raw", tag]
        )
        if "sha256:" + hashlib.sha256(raw).hexdigest() != pins[name]:
            yield name


def main():
    event = os.environ["GITHUB_EVENT_NAME"]
    main_branch = os.environ["GITHUB_REF"] == "refs/heads/main"
    tip = git("rev-parse", "refs/remotes/origin/catalog") if main_branch else ""
    pins = {}
    base = None
    if event == "pull_request":
        base = os.environ["PR_BASE"]
    elif event == "push":
        if main_branch:
            base, pins = previous(tip)
        else:
            base = git("merge-base", "origin/main", "HEAD")

    verify = release = ALL
    if base:
        paths = changes(base)
        if main_branch:
            # Tests are checked per push. Only image inputs accumulate since release.
            start = os.environ["PUSH_BEFORE"]
            paths -= TESTS
            if (
                start == "0" * 40
                or subprocess.run(
                    ["git", "cat-file", "-e", start], check=False
                ).returncode
            ):
                paths |= TESTS
            else:
                paths |= changes(start) & TESTS
        before = git("show", base + ":Dockerfile")
        after = git("show", "HEAD:Dockerfile")
        verify, release = plan(paths, before, after, pins)
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print("verify=" + json.dumps(sorted(verify)), file=out)
        print("release=" + json.dumps(sorted(release)), file=out)
        print(
            "reuse=" + json.dumps({k: v for k, v in pins.items() if k not in release}),
            file=out,
        )
        print("catalog=" + tip, file=out)


if __name__ == "__main__":
    main()
