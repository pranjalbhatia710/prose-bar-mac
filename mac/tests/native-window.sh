#!/bin/bash
# Launch Services brings the real window forward on the disposable desktop.
# open -W reports a launch, not the child's exit code. Require its own receipt.
set -euo pipefail
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${RUNNER_OS:-}" == macOS ]]
case "${1:-}" in --pad-check|--record-check) ;; *) exit 2 ;; esac
base="$(mktemp -d "$RUNNER_TEMP/window-check.XXXXXX")"
trap 'rm -rf "$base"' EXIT
touch "$base/out" "$base/err"
open -n -W --stdout "$base/out" --stderr "$base/err" \
    --env GITHUB_ACTIONS=true --env RUNNER_ENVIRONMENT=github-hosted \
    --env "RUNNER_TEMP=$RUNNER_TEMP" --env "PROSE_PRECISION=${PROSE_PRECISION:-0}" \
    "$PWD/mac/build/Prose Bar.app" --args "$1"
cat "$base/out"
if ! grep -q '^PASS  Window check complete$' "$base/out"; then
    tail -30 "$base/err" >&2
    exit 1
fi
