#!/bin/bash
# SwiftPM fetches the pinned ASR library. Model weights are downloaded in setup.
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    "") run_checks=1 ;;
    --package-only) run_checks=0 ;;
    *) echo "Usage: ./build.sh [--package-only]" >&2; exit 2 ;;
esac
mkdir -p build
stage="$(mktemp -d build/tmp.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/Prose Bar.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
plutil -lint Info.plist
cp Info.plist "$app/Contents/Info.plist"
python3 - "$app/Contents/Resources/rules.js" <<'PY'
import sys, json
from pathlib import Path
html = Path('../index.html').read_text(encoding='utf-8')
def script(name):
    tag='<script id="'+name+'">'
    assert html.count(tag)==1
    return html.split(tag)[1].split('</script>')[0]
model = Path('../model')
tagger = '\n;\n'.join((model/name).read_text(encoding='utf-8') for name in ('tagger.js','suggestion.js','review.js','repetition.js','evidence.js','evidence-plus.js'))
weights = json.loads((model/'weights.json').read_text())
assert weights == json.loads((model/'regression.json').read_text())['trained']
tagger += '\n;const cleanupModel = ' + json.dumps(weights) + ';\n'
tagger += 'cleanupModel.pauseGuard = conservativePauseGuard;\n'
bridge = """
globalThis.previewPauses = (line,channel) => {
  const suggestion = reviewedCleanup(line,channel,cleanupModel)
  return lostRepetition(line,suggestion) ? line : suggestion
}
globalThis.reviewDraft = function(source,channel,proposal,voice) {
  const state = {...ProseDesk.defaults(),channel,draft:source}
  if (Array.isArray(voice)) state.voices[channel+'/default'] = voice
  const text = proposal === null ? ProseDesk.suggest(state) : proposal
  const repeated = lostRepetition(source,text)
  if (proposal === null && repeated) return {text:source,warning:''}
  const flags = ProseDesk.issues({...state,result:text})
  if (repeated) flags.push('A repeated word changed. Check the name, grammar or emphasis.')
  return {text, warning:flags.join(' ')}
}
"""
Path(sys.argv[1]).write_text('globalThis.window=globalThis;\n'+script('engine')+'\n;\n'+script('rules')+'\n;\n'+tagger+bridge,encoding='utf-8')
PY
cp Art/Mark.tiff "$app/Contents/Resources/Prose.tiff"
cp Art/Mark.icns "$app/Contents/Resources/Prose.icns"
pkg="$stage/Package"
mkdir -p "$pkg/Sources/ProseBar" "$pkg/Sources/ClientBoundary/include"
cp Package.swift "$pkg/"
cp Boundary.m "$pkg/Sources/ClientBoundary/"
cp Boundary.h "$pkg/Sources/ClientBoundary/include/"
cp KeyboardChoice.swift Insertion.swift Pad.swift PadSweep.swift ProseSettings.swift Setup.swift Account.swift Voice.swift \
    ProseBar.swift Mascot.swift DictationBar.swift InlineInk.swift InkDelta.swift \
    Writing.swift ShortEncoder.swift CompletedWindows.swift ModernSpeech.swift StreamingSpeech.swift Vocabulary.swift LiveCheck.swift \
    DictationMetrics.swift SpeechAgreement.swift SpeechInput.swift Target.swift ProseConnector.swift \
    tests/SelectionCheck.swift tests/InputClientCheck.swift tests/DirectAdversary.swift \
    tests/APIPathCheck.swift tests/VoiceCheck.swift tests/StreamingCheck.swift \
    tests/SpeedCheck.swift tests/AccentCheck.swift tests/PadCheck.swift tests/FilmCheck.swift \
    tests/ResumeCheck.swift tests/PassageCheck.swift "$pkg/Sources/ProseBar/"
# Compile C separately as a module so the Swift package works without an Xcode project.
args=(--package-path "$pkg" --configuration release --jobs 2 --product ProseBar)
if [[ "${PROSE_LONG_TEST:-}" = 1 ]]; then
    [[ "${RUNNER_ENVIRONMENT:-}" = github-hosted && "$run_checks" = 0 ]] || exit 2
    args+=(-Xswiftc -DPROSE_LONG_TEST)
    cp tests/LongCheck.swift "$pkg/Sources/ProseBar/"
    PROSE_WINDOWS_DIR="$RUNNER_TEMP/graphs"
fi
if [[ "${PROSE_WINDOW_TEST:-}" = 1 ]]; then
    [[ "${RUNNER_ENVIRONMENT:-}" = github-hosted && "$run_checks" = 0 ]] || exit 2
    args+=(-Xswiftc -DPROSE_WINDOW_TEST)
    cp tests/WindowCheck.swift "$pkg/Sources/ProseBar/"
    PROSE_WINDOWS_DIR="$RUNNER_TEMP/graphs"
fi
cp Parakeet-NOTICE.txt "$app/Contents/Resources/"
# The release builder specializes only the graph. A developer can still
# compile offline against cached sources without enabling the optimization.
if [[ -n "${PROSE_WINDOWS_DIR:-}" ]]; then
    graphs="$app/Contents/Resources/ShortWindows"
    mkdir "$graphs"
    cp "$PROSE_WINDOWS_DIR/Manifest.json" "$PROSE_WINDOWS_DIR/Encoder64.mlmodel" "$graphs/"
    if [[ "${PROSE_WINDOW_TEST:-}" != 1 ]]; then
        cp "$PROSE_WINDOWS_DIR/Encoder112.mlmodel" "$graphs/"
    fi
    if [[ -f "$PROSE_WINDOWS_DIR/EncoderShared1.mlmodel" ]]; then
        cp "$PROSE_WINDOWS_DIR/EncoderShared1.mlmodel" "$graphs/"
    fi
    if [[ "${PROSE_WINDOW_TEST:-}" = 1 ]]; then
        cp "$PROSE_WINDOWS_DIR/Encoder40.mlmodel" "$graphs/"
    fi
fi
# Only the disposable timing build includes selectable preview controls.
if [[ "${PROSE_TIMING_BUILD:-}" = 1 ]]; then
    [[ "${RUNNER_ENVIRONMENT:-}" = github-hosted && "$run_checks" = 0 ]] || exit 2
    args+=(-Xswiftc -DPROSE_TIMING_BUILD)
fi
swift build "${args[@]}"
bin=$(swift build --package-path "$pkg" --configuration release --show-bin-path)
cp "$bin/ProseBar" "$app/Contents/MacOS/ProseBar"
audio="$pkg/.build/checkouts/FluidAudio"
cp "$audio/LICENSE" "$app/Contents/Resources/FluidAudio-LICENSE.txt"
if [[ -f "$audio/NOTICE" ]]; then
    cp "$audio/NOTICE" "$app/Contents/Resources/FluidAudio-NOTICE.txt"
fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if (( run_checks )); then
    "$app/Contents/MacOS/ProseBar" --self-test ../challenge-a.json ../challenge-b.json
    "$app/Contents/MacOS/ProseBar" --cleanup-check ../model
    "$app/Contents/MacOS/ProseBar" --api-path-check
    "$app/Contents/MacOS/ProseBar" --input-check
    "$app/Contents/MacOS/ProseBar" --selection-check
    "$app/Contents/MacOS/ProseBar" --layout-check
    swiftc -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" \
        ProseConnector.swift tests/ConnectorTests.swift -o "$stage/ConnectorTests"
    "$stage/ConnectorTests"
fi
ditto --norsrc --keepParent -c -k "$app" "$stage/Prose-Bar-Mac.zip"
if (( run_checks )); then
    python3 -B tests/verify-transfer.py "$stage/Prose-Bar-Mac.zip"
else
    echo "Package only. No app or test executables run."
fi
if [[ -e "build/Prose Bar.app" ]]; then
    mv "build/Prose Bar.app" "$stage/previous-build.app"
fi
mv "$app" "build/Prose Bar.app"
mv "$stage/Prose-Bar-Mac.zip" "../Prose-Bar-Mac.zip"
echo "Built mac/build/Prose Bar.app and Prose-Bar-Mac.zip"
