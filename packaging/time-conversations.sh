#!/bin/bash
# Compare both signed app payloads against the SAME paced clips on one
# disposable Mac. Reverse block order on the other OS. No mic or keys.
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" == github-hosted && "$RUNNER_OS" == macOS ]]
[[ "$GITHUB_REPOSITORY" == pranjalbhatia710/prose-bar-mac ]]
old="$RUNNER_TEMP/baseline/Prose Bar.app/Contents/MacOS/ProseBar"
new="$HOME/Library/Input Methods/Prose Bar.app/Contents/MacOS/ProseBar"
test -x "$old" && test -x "$new"
export PROSE_PRECISION=1
export PROSE_ACCENT_DIR="$RUNNER_TEMP/replay-fixed"
test ! -e "$PROSE_ACCENT_DIR"
finish() {
    for doc in dist/turns-{old,new}.json dist/development-replay.json; do
        if [[ -s "$doc" ]]; then
            jq -c '.rows[] | select(.failure or .exceededOriginalDeadline or (.matchesFullWindow == false)) |
                  {id,errors,failure,lastPhase,elapsedMs,afterStopMs,timing,matchesFullWindow}' "$doc"
        fi
    done
    rm -rf "$PROSE_ACCENT_DIR"
}
trap finish EXIT
python3 benchmarks/holdout.py "$PROSE_ACCENT_DIR"
export PROSE_HOLDOUT=1
case "$(sw_vers -productVersion)" in
    15.*) order=(old new) ;;
    26.*) order=(new old) ;;
    *) exit 2 ;;
esac
for name in "${order[@]}"; do
    echo "Same host, 24 paced recordings, $name"
    export PROSE_ACCENT_REPORT="$PWD/dist/turns-$name.json"
    if [[ "$name" = new ]]; then
        PROSE_PARITY=1 "$new" --accent-check
    else
        "$old" --accent-check
    fi
done
rm -rf "$PROSE_ACCENT_DIR"
unset PROSE_HOLDOUT
python3 benchmarks/fetch_accents.py "$PROSE_ACCENT_DIR"
export PROSE_ACCENT_REPORT="$PWD/dist/development-replay.json"
PROSE_PARITY=1 "$new" --accent-check
