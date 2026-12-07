#!/usr/bin/env bash
# Checks one entitlement key on a signed bundle. No pipe into grep -q, so
# codesign cannot get SIGPIPE, and a failing codesign never counts as a pass.
# Usage: mac-entitlement-check.sh <bundle> <must-have|must-not-have> <key>
set -euo pipefail

usage() {
  echo "Usage: $(basename "$0") <bundle> <must-have|must-not-have> <entitlement-key>" >&2
}

if [[ $# -ne 3 || -z "$1" || -z "$3" ]]; then
  usage
  exit 2
fi
BUNDLE="$1"
MODE="$2"
KEY="$3"
if [[ "$MODE" != "must-have" && "$MODE" != "must-not-have" ]]; then
  echo "ERROR: unknown mode '$MODE'." >&2
  usage
  exit 2
fi

rc=0
OUTPUT="$(codesign -d --entitlements :- "$BUNDLE" 2>/dev/null)" || rc=$?
if [[ "$rc" -ne 0 ]]; then
  echo "ERROR: could not read entitlements from $BUNDLE (codesign -d exited $rc)." >&2
  exit 1
fi

# Capture first, then match: grep -q would exit on the first hit.
if grep -qF -- "$KEY" <<<"$OUTPUT"; then
  PRESENT=true
else
  PRESENT=false
fi

if [[ "$MODE" == "must-have" ]]; then
  if [[ "$PRESENT" == true ]]; then
    exit 0
  fi
  echo "ERROR: $MODE check failed: $BUNDLE is missing entitlement $KEY." >&2
  exit 1
fi

if [[ "$PRESENT" == false ]]; then
  exit 0
fi
echo "ERROR: $MODE check failed: $BUNDLE has entitlement $KEY." >&2
exit 1
