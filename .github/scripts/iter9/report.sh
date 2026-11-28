#!/usr/bin/env bash
# TEMPORARY: a failed step publishes what it can here, because Actions logs need auth.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
{
    echo "delivery failed"
    echo "head=$(git rev-parse --short HEAD)"
    echo "--- live log"
    tail -60 .github/scripts/iter9/live.log 2>/dev/null || echo "(none)"
    echo "--- status"
    git status --short
} > /tmp/report.txt
git checkout -q refinement-polish >/dev/null 2>&1 || true
mkdir -p .github/scripts/iter9
cp -f /tmp/report.txt .github/scripts/iter9/report.txt
git add -f .github/scripts/iter9/report.txt
git add -f .github/scripts/iter9/live.log 2>/dev/null || true
git -c user.name="kidseib" -c user.email="kidseib@users.noreply.github.com" \
    commit -q -m "chore: 1.9.0 delivery report (failure)"
git push origin HEAD:refinement-polish || true
