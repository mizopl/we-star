#!/bin/sh
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PKG_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
METRICS="$PKG_DIR/object/metrics_summary_replogle_k562.json"
VERIFIER="$SCRIPT_DIR/verify.py"
if [ -x /opt/homebrew/bin/python3 ]; then
    PYTHON=/opt/homebrew/bin/python3
else
    PYTHON=python3
fi
"$PYTHON" "$VERIFIER" "$METRICS"
