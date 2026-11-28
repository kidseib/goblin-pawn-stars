#!/usr/bin/env bash
# TEMPORARY: remove every delivery file, leaving only the release commit behind.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
rm -rf dist
git rm -r -q .github/scripts
git rm -q .github/workflows/apply-iter9.yml
rm -rf .github/scripts
git commit -q -m "chore: remove the 1.9.0 delivery scaffolding"
git push origin HEAD:refinement-polish
