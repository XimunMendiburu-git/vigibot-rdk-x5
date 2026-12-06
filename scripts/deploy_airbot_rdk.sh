#!/bin/bash
# Deploy airbot package + SDK vendor to RDK (run from Windows via plink or on-board).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
echo "Deploy from $ROOT — use pscp from Windows host."
