#!/usr/bin/env bash
# TEMPORARY: both recorded benchmarks, so the release cannot ship a regression.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
node tools/sim_30min.js > /tmp/sim-short.txt 2>&1
grep -q "FINAL" /tmp/sim-short.txt
tail -3 /tmp/sim-short.txt
node tools/sim_campaign.js --hours 4 --seeds 4 > /tmp/sim-long.txt 2>&1
grep -q "Marta done" /tmp/sim-long.txt
tail -6 /tmp/sim-long.txt
