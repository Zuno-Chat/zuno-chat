#!/usr/bin/env bash
set -uo pipefail

failures="$(dirname "$0")/network_failures.txt"
read -r -a waits <<<"${RETRY_WAITS:-60 180}"
log=$(mktemp)
trap 'rm -f "$log"' EXIT

try=1
while :; do
  "$@" 2>&1 | tee "$log"
  code=${PIPESTATUS[0]}
  if [ "$code" -eq 0 ] || [ "$try" -ge 3 ] || ! grep -Eqf "$failures" "$log"; then
    exit "$code"
  fi
  wait=${waits[try - 1]}
  try=$((try + 1))
  echo "::warning::Network failure; try $try of 3 in ${wait}s."
  sleep "$wait"
done
