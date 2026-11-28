#!/usr/bin/env bash
# TEMPORARY: a failed step publishes what it can here, because Actions logs need auth.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
report=".github/scripts/iter9/report.txt"
{
    echo "delivery failed"
    echo "head=$(git rev-parse --short HEAD) branch=$(git branch --show-current)"
    echo "--- status"
    git status --short
    echo "--- sim tail"
    tail -20 /tmp/sim-short.txt /tmp/sim-long.txt 2>/dev/null || echo "(none)"
} > "$report"
git checkout -- . >/dev/null 2>&1 || true
git add -f "$report"
git -c user.name="kidseib" -c user.email="kidseib@users.noreply.github.com" \
    commit -q -m "chore: 1.9.0 delivery report (failure)"
git push origin HEAD:refinement-polish || true
