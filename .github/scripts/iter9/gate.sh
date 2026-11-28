#!/usr/bin/env bash
# TEMPORARY: the full project gate on the patched tree.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
npm ci --no-audit --no-fund
npm run check
npm test
