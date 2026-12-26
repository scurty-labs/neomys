#!/usr/bin/env bash
# Real-GPU correctness gate. Run this on a machine with a GPU and an X display (a self-hosted runner
# is the intended CI host); scripts/test.sh --gpu rejects software devices. The gate requires GPU timestamps,
# allows vendor-specific golden tolerance, and enforces a frame budget so a performance regression is
# visible instead of being a number in a log.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
export NEOMYS_REQUIRE_GPU_TIMESTAMPS="${NEOMYS_REQUIRE_GPU_TIMESTAMPS:-1}"
export NEOMYS_FRAME_BUDGET_MS="${NEOMYS_FRAME_BUDGET_MS:-50}"
export NEOMYS_GOLDEN_MAX_CHANNEL="${NEOMYS_GOLDEN_MAX_CHANNEL:-12}"
export NEOMYS_GOLDEN_MAX_DIFF_PERCENT="${NEOMYS_GOLDEN_MAX_DIFF_PERCENT:-1.0}"

exec "$ROOT/scripts/test.sh" --gpu "$@"
