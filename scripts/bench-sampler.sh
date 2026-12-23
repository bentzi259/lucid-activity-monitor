#!/bin/zsh
# Sampler cost per pass (release build). Usage: scripts/bench-sampler.sh [--fast]
set -euo pipefail
cd "${0:A:h}/.."
SCRATCH=${SCRATCH:-.build-t}
swift build -c release --scratch-path "$SCRATCH" --product LucidBench >/dev/null
"$SCRATCH/release/LucidBench" bench "$@"
