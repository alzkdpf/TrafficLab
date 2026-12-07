#!/usr/bin/env python3
"""Inspect the Git index or outgoing commit trees without printing matched data."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys

from release_policy import PRIVATE_DIRS, check_content, check_path, require

PERSONAL_EMAIL = re.compile(
    rb"[a-z0-9._%+-]+@(?:gmail|googlemail|naver|daum|kakao|icloud|outlook|hotmail|yahoo|protonmail|proton)\.[a-z]{2,}",
    re.IGNORECASE,
)
EXTRA_DIRS = {"node_modules", ".venv", "venv", "captures", "exports"}
EXTRA_SUFFIXES = {".app", ".dmg", ".pyc", ".pem", ".cer", ".crt", ".zip", ".mobileprovision"}
PUBLIC_SUFFIX_LIST = "reference/public_suffix_list.dat"
# This pinned public upstream file contains public contact addresses in comments.
PUBLIC_SUFFIX_DIGEST = "76e4a8d1e76dae8db6da3829024108c02203c4e4b5a4301b5717564b05c7966d"


def git(*args):
    return subprocess.check_output(("git", *args))


def entries(data):
    for record in data.split(b"\0"):
        if record:
            meta, name = record.split(b"\t", 1)
            yield meta.split(), os.fsdecode(name)


def check_blob(path, mode, oid):
    relative = Path(path)
    check_path(relative)
    require(not (PRIVATE_DIRS | EXTRA_DIRS).intersection(part.lower() for part in relative.parts),
            f"Generated or private directory: {path}")
    require(not any(Path(part).suffix.lower() in EXTRA_SUFFIXES for part in relative.parts),
            f"Generated or private file: {path}")
    if mode == b"160000":
        return
    contents = git("cat-file", "blob", oid.decode("ascii"))
    if mode == b"120000":
        require(not os.path.isabs(os.fsdecode(contents)), f"Absolute symlink: {path}")
    check_content(contents, path)
    upstream_list = path == PUBLIC_SUFFIX_LIST and hashlib.sha256(contents).hexdigest() == PUBLIC_SUFFIX_DIGEST
    if not upstream_list and b"\0" not in contents:
        require(not PERSONAL_EMAIL.search(contents), f"Personal email address: {path}")


def check_identity(identity, label):
    require(not PERSONAL_EMAIL.search(identity), f"Personal email address in {label}; use a public commit address")


def check_index():
    for role in ("AUTHOR", "COMMITTER"):
        check_identity(git("var", f"GIT_{role}_IDENT"), f"Git {role.lower()} identity")
    changed = set(git("diff", "--cached", "--name-only", "--diff-filter=ACMRT", "-z").split(b"\0"))
    for (mode, oid, stage), path in entries(git("ls-files", "--stage", "-z")):
        if stage == b"0" and os.fsencode(path) in changed:
            check_blob(path, mode, oid)


def check_message():
    lines = Path(sys.argv[2]).read_bytes().splitlines()
    message = b"\n".join(line for line in lines if not line.lstrip().startswith(b"#"))
    check_content(message, "commit message")
    check_identity(message, "commit message")


def check_push():
    seen_blobs = set()
    seen_commits = set()
    for line in sys.stdin:
        _, local, _, remote = line.split()
        if not local.strip("0"):
            continue
        remote_exists = remote.strip("0") and subprocess.run(
            ["git", "cat-file", "-e", remote + "^{object}"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        ).returncode == 0
        if git("cat-file", "-t", local).strip() == b"tag":
            tag = git("cat-file", "tag", local)
            check_content(tag, "annotated tag")
            check_identity(tag, "annotated tag")
        commit_oid = git("rev-parse", "--verify", local + "^{commit}").decode().strip()
        revision = [commit_oid] + (["^" + remote] if remote_exists else [])
        for commit in git("rev-list", *revision).decode().splitlines():
            if commit in seen_commits:
                continue
            seen_commits.add(commit)
            metadata = git("show", "-s", "--format=%ae%n%ce%n%B", commit)
            check_identity(metadata, f"commit {commit[:12]}")
            check_content(metadata, f"commit {commit[:12]}")
            for (mode, _, oid), path in entries(git("ls-tree", "-r", "-z", commit)):
                key = (path, mode, oid)
                if key not in seen_blobs:
                    check_blob(path, mode, oid)
                    seen_blobs.add(key)


if __name__ == "__main__":
    try:
        {"index": check_index, "message": check_message, "push": check_push}[sys.argv[1]]()
    except (RuntimeError, subprocess.CalledProcessError, OSError, ValueError) as error:
        sys.exit(f"TrafficLab publication check blocked this operation: {error}")
    print("TrafficLab publication check passed.")
