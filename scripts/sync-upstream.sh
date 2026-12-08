#!/usr/bin/env bash
# Bring upstream's dependency material into a branch, ready for a PR.
#
# Our pins follow quantbelt/jupyter-quant: Dependabot does not run here. Upstream
# merges dependency PRs daily and its CI resolves the base *and* the extras
# (`pip install .[bayes,sk-util]`), which is the check this repo was missing.
# What stays ours: the image (digest-pinned bases, smoke test), the workflows,
# the research additions in pyproject.toml, and .env-dist.
#
#   ./scripts/sync-upstream.sh            # branch sync/upstream-YYYYMMDD + commit
#   ./scripts/sync-upstream.sh --pr       # ... and push + open the PR
#
# Nothing here publishes or merges: the PR runs publish-ghcr's build and smoke
# test like any other change.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/quantbelt/jupyter-quant.git}"
UPSTREAM_REF="${UPSTREAM_REF:-master}"
BASE="${BASE:-origin/master}"
BRANCH="${BRANCH:-sync/upstream-$(date -u +%Y%m%d)}"
OPEN_PR=0
[ "${1:-}" = "--pr" ] && OPEN_PR=1

git remote get-url upstream >/dev/null 2>&1 || git remote add upstream "$UPSTREAM_URL"
git fetch --quiet upstream "$UPSTREAM_REF"
UP="upstream/$UPSTREAM_REF"

behind=$(git rev-list --count "$BASE..$UP")
if [ "$behind" -eq 0 ]; then
  echo "already level with $UP - nothing to sync"
  exit 0
fi
echo "absorbing $behind commit(s) from $UP"

[ -z "$(git status --porcelain)" ] || { echo "working tree is dirty; commit or stash first" >&2; exit 1; }

git checkout --quiet -B "$BRANCH" "$BASE"
[ -f scripts/sync_upstream_resolve.py ] || {
  echo "scripts/sync_upstream_resolve.py is missing on $BASE - land the sync tooling on master first" >&2
  exit 1
}
if git merge --no-ff --no-commit "$UP" >/dev/null 2>&1; then
  echo "merge applied cleanly"
else
  echo "conflicts:"
  git diff --name-only --diff-filter=U | sed 's/^/  /'
fi

python3 scripts/sync_upstream_resolve.py

git commit --quiet -m "chore(deps): absorb $behind commit(s) from upstream

Brings the dependency set to $UP ($(git rev-parse --short "$UP")), which
upstream has already validated in its own CI (build + install with the bayes
and sk-util extras). Conflicts resolved by scripts/sync_upstream_resolve.py:
upstream's pyproject dependencies plus our research additions, upstream's
uv.lock rebuilt for those additions, .env-dist ours, docker-publish.yml still
deleted."

echo
echo "resolved and committed on $BRANCH:"
git --no-pager diff --stat "$BASE"...HEAD | tail -5
echo
if [ "$OPEN_PR" -eq 1 ]; then
  git push --quiet -u origin "$BRANCH"
  gh pr create --base master --head "$BRANCH" \
    --title "chore(deps): absorb $behind commit(s) from upstream" \
    --body "Dependency sync from \`$UP\` (\`$(git rev-parse --short "$UP")\`), per the policy that upstream owns version choice and this repo validates the image.

Upstream merges dependency PRs daily and its CI runs \`python -m build\` plus \`pip install .[bayes,sk-util]\`, which resolves the extras this repo's image build deliberately skips. That is the check that was missing here.

Conflicts are resolved by \`scripts/sync_upstream_resolve.py\`:

- \`pyproject.toml\` — upstream's dependencies plus our research additions block
- \`uv.lock\` — upstream's, rebuilt for those additions
- \`.env-dist\` — ours (upstream keeps \`IMAGE_VERSION\` there; we compute it)
- \`.github/workflows/docker-publish.yml\` — stays deleted

Gate: this PR's own build + smoke test, plus the new \`Dependency graph resolves\` job."
else
  echo "next: git push -u origin $BRANCH && gh pr create --base master --head $BRANCH"
fi
