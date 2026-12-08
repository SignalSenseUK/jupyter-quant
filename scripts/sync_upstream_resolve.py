#!/usr/bin/env python3
"""Resolve an upstream sync in progress, then relock and prove the graph resolves.

Run by scripts/sync-upstream.sh after `git merge upstream/master` stopped on
conflicts. The policy this encodes:

  pyproject.toml       upstream's dependencies, plus our research additions
  uv.lock              upstream's, regenerated for the additions above
  .env-dist            ours - upstream keeps IMAGE_VERSION there, we compute it
  docker-publish.yml   stays deleted (publish-ghcr.yml replaced it)

Anything else conflicting is a human decision: the script stops rather than
guessing. `uv lock` runs with a uv new enough to write lock revision 5; an older
uv rewrites the file in an older format (revision 3) without saying so.
"""
from __future__ import annotations

import re
import shutil
import subprocess
import sys
from pathlib import Path

BLOCK_START = "# >>> qr research environment additions"
BLOCK_START_LEGACY = "# research environment additions"
BLOCK_END = "# <<< qr research environment additions"
TAKE_UPSTREAM = ("pyproject.toml", "uv.lock")
KEEP_OURS = (".env-dist",)
STAY_DELETED = (".github/workflows/docker-publish.yml",)
MIN_UV = (0, 13)


def run(*cmd: str, check: bool = True, capture: bool = True) -> str:
    r = subprocess.run(cmd, text=True, capture_output=capture)
    if check and r.returncode:
        sys.exit(f"FAILED: {' '.join(cmd)}\n{r.stdout or ''}{r.stderr or ''}")
    return (r.stdout or "") + (r.stderr or "")


def git(*args: str, check: bool = True) -> str:
    return run("git", *args, check=check)


def unmerged() -> list[str]:
    return [p for p in git("diff", "--name-only", "--diff-filter=U").splitlines() if p.strip()]


def merge_head() -> str:
    return Path(".git/MERGE_HEAD").read_text().split()[0]


def extract_research_block(text: str) -> str:
    """Our additions, from the base branch's pyproject, normalised to sentinels."""
    lines = text.splitlines(keepends=True)
    start = next((i for i, ln in enumerate(lines)
                  if ln.strip().startswith((BLOCK_START, BLOCK_START_LEGACY))), None)
    if start is None:
        sys.exit("cannot find the research-additions block in the base pyproject.toml")
    body = []
    for line in lines[start:]:
        stripped = line.strip()
        if stripped.startswith(BLOCK_END) or stripped == "]":
            break
        if stripped.startswith((BLOCK_START, BLOCK_START_LEGACY)):
            continue
        body.append(line)
    if not any(line.strip().startswith('"') for line in body):
        sys.exit("the research-additions block is empty - refusing to drop the packages")
    return f"    {BLOCK_START} - kept across upstream syncs\n" + "".join(body) + f"    {BLOCK_END}\n"


def insert_at_end_of_dependencies(text: str, block: str) -> str:
    lines = text.splitlines(keepends=True)
    try:
        start = next(i for i, ln in enumerate(lines) if ln.startswith("dependencies = ["))
    except StopIteration:
        sys.exit("no `dependencies = [` in the upstream pyproject.toml")
    end = next(i for i in range(start + 1, len(lines)) if lines[i].strip() == "]")
    if not lines[end - 1].rstrip("\n").endswith(","):
        lines[end - 1] = lines[end - 1].rstrip("\n") + ",\n"
    return "".join(lines[:end]) + block + "".join(lines[end:])


def uv_command() -> str:
    """uv >= MIN_UV, falling back to uvx if the local one is older."""
    local = shutil.which("uv")
    candidates = ([local] if local else []) + ["uvx --from uv==0.13.13 uv"]
    for cand in candidates:
        try:
            out = run(*cand.split(), "--version", check=False)
        except OSError:
            continue
        m = re.search(r"uv (\d+)\.(\d+)", out)
        if m and (int(m.group(1)), int(m.group(2))) >= MIN_UV:
            if local and cand != local:
                print(f"note: local uv is older than {MIN_UV[0]}.{MIN_UV[1]}; using {cand}")
            return cand
    sys.exit(f"need uv >= {MIN_UV[0]}.{MIN_UV[1]} to keep the lock format (brew upgrade uv)")


def resolve() -> None:
    conflicted = unmerged()
    if not conflicted:
        print("merge was clean; nothing to resolve")
        return
    unexpected = [p for p in conflicted if p not in TAKE_UPSTREAM + KEEP_OURS + STAY_DELETED]
    if unexpected:
        sys.exit("unexpected conflict - resolve by hand: " + ", ".join(unexpected))

    block = extract_research_block(git("show", "HEAD:pyproject.toml"))
    upstream_pyproject = git("show", f"{merge_head()}:pyproject.toml")

    for path in conflicted:
        if path == "pyproject.toml":
            Path(path).write_text(insert_at_end_of_dependencies(upstream_pyproject, block))
            git("add", path)
            print(f"resolved {path}: upstream dependencies + our research block")
        elif path == ".env-dist":
            git("checkout", "--ours", "--", path)
            git("add", path)
            print(f"resolved {path}: ours")
        elif path == ".github/workflows/docker-publish.yml":
            git("rm", "-q", "-f", "--", path)
            print(f"resolved {path}: stays deleted")


def relock() -> None:
    uv = uv_command()
    # A textually merged lock is meaningless: take upstream's, then rebuild it
    # with our additions so it describes both trees.
    git("checkout", merge_head(), "--", "uv.lock")
    out = run(*uv.split(), "lock", check=False)
    print("\n".join(out.splitlines()[-12:]))
    if not Path("uv.lock").read_text().startswith("version = 1"):
        sys.exit("uv.lock does not look like a lockfile any more")
    git("add", "uv.lock")
    run(*uv.split(), "lock", "--check")
    print("uv lock --check: ok")


def main() -> int:
    if "--relock" in sys.argv:
        relock()
        return 0
    resolve()
    relock()
    print("\nnext: uv sync --locked --all-extras --dry-run   # proves the extras resolve")
    return 0


if __name__ == "__main__":
    sys.exit(main())
