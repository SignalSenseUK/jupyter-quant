#!/usr/bin/env bash
# Open the sync pull request through the REST API, against an explicit repo.
#
# Two things go wrong with `gh pr create` from this clone, and both come from gh
# guessing which repository it is in: with an `upstream` remote added, gh resolves
# the repo to quantbelt/jupyter-quant, so `--head <branch>` names a branch that
# does not exist there and GraphQL answers
#
#   Head sha can't be blank, Base sha can't be blank,
#   No commits between master and sync/upstream-YYYYMMDD
#
# for a branch that is genuinely ahead. REST with `owner:branch`, and a repo read
# from `origin` rather than from gh, is deterministic; it also takes the body from
# a file, which keeps a multi-paragraph body out of the shell parser (cron has no
# one to approve a flagged command line).
#
# Usage: open-sync-pr.sh <branch> <title> <body-file> [base]
# Prints the PR URL. An already-open PR for the branch is reported, not an error.
set -euo pipefail

BRANCH="${1:?usage: open-sync-pr.sh <branch> <title> <body-file> [base]}"
TITLE="${2:?missing title}"
BODY_FILE="${3:?missing body file}"
BASE="${4:-master}"

# Always the fork: `gh repo view` answers with `upstream` here, which is how the
# GraphQL path ended up asking for a pull request between two other refs.
repo_from_origin() {
  local url
  url=$(git remote get-url origin) || return 1
  case "$url" in
    git@github.com:*) url="${url#git@github.com:}" ;;
    ssh://git@github.com/*) url="${url#ssh://git@github.com/}" ;;
    https://github.com/*) url="${url#https://github.com/}" ;;
    *) return 1 ;;
  esac
  printf '%s\n' "${url%.git}"
}

REPO="${REPO:-$(repo_from_origin)}"
[ -n "$REPO" ] || { echo "cannot work out the target repo from origin" >&2; exit 1; }
OWNER="${REPO%%/*}"

if out=$(gh api -X POST "repos/$REPO/pulls" \
      -f "title=$TITLE" \
      -f "head=$OWNER:$BRANCH" \
      -f "base=$BASE" \
      -F "body=@$BODY_FILE" \
      --jq .html_url 2>&1); then
  printf '%s\n' "$out"
  exit 0
fi

# A "pull request already exists" 422 is the one failure that is not one.
if printf '%s' "$out" | grep -qi "already exists"; then
  existing=$(gh pr list -R "$REPO" --head "$BRANCH" --state open --json url --jq '.[0].url')
  echo "PR already open: ${existing:-$BRANCH}" >&2
  [ -n "$existing" ] && printf '%s\n' "$existing"
  exit 0
fi

echo "pull request creation failed in $REPO: $out" >&2
exit 1
