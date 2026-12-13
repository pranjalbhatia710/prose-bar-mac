# Prose Bar for Mac

**0.6.0 source preview** · Apple silicon · English

Dictate into a writing app with **Option + Shift + Space**. Press the shortcut again to finish. Prose can type the final transcript directly or show edits first. It never sends a message.

This version includes a new local Parakeet speech path and installer. Native runtime validation is pending. There is no notarized binary in this source preview.

## Install

1. Download the source ZIP for this branch and extract it. Keep the entire folder together. The build requires macOS 14 or later and a recent Apple toolchain with Swift 6.2, macOS 26 SDK and Python 3. If your OS cannot install those tools, use the [offline browser editor](index.html) instead.
2. Open **Install.command**. Use only a source archive you trust. If Apple’s developer tools are missing, the installer asks macOS to offer them. Once installation finishes, run **Install.command** again. The first build downloads the [pinned FluidAudio library](https://github.com/FluidInference/FluidAudio/tree/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb). It builds with two compiler jobs, signs locally and installs in your own Library. No administrator account or API key is required. If macOS blocks the script, review the source before proceeding. Do not disable Gatekeeper.
3. Choose **Parakeet** for local streaming. The first download requires internet. English recognition runs on your Mac. Alternatively, choose Apple Speech for on-device US English with per-app vocabulary. Apple Speech requires a separate speech permission.
4. Choose **Try microphone** and say “I might be free Friday after six.” Press Stop. Check the last words and the timing. This sample stays in setup. If the microphone is denied, open Microphone settings and enable Prose Bar. You can also skip the sample.
5. Choose **Type what I say** to put final words straight into a verified field, or **Review local edits** to check proposed changes before applying them. Try **Prose Pad** first. Press ⌘Z in the editor to undo.

## Use another app

In **System Settings → Keyboard → Text Input → Edit**, add Prose Bar under English, then select it in the macOS input menu. You control whether to enable the input source. Prose uses the input method client for the active document and does not record ordinary typing. Switch back to your usual input source at any time.

Click an empty caret in TextEdit, Notes, Mail or Messages. Press **⌥⇧Space**, speak, then press it again. For other apps installed directly in Applications, bring the app forward and open **Prose → Try direct insertion in [app]**. Toggle it again to remove access. Each supported field still needs to expose a stable identifier, document, caret and range. A browser is a single app for these settings. Sites do not get separate profiles.

If the shortcut is taken, click the three strokes to start or finish. If the input source is unavailable or a selection changes, look for **Copied** and paste with **⌘V**. If the app cannot confirm a write, check the field first. Prose won’t retry the insertion. Hosts that ignore explicit ranges or reuse field identities cannot be made safe by an input method alone. Leave opt-in off there. Avoid sensitive fields. No universal app compatibility is claimed.

## Preferences and privacy

- **Set up Prose** reopens the three steps. Completing setup disables automatic API edits. **Type a draft** works without a microphone.
- **My voice for this app** stores style settings separately for each app and writing channel. **Timing & accuracy** displays the last run and compares it with a reference you type. Time to delivery includes any manual review.
- Parakeet receives audio in memory and keeps model weights on this Mac. The input source can read the active field locally to verify a write. The app does not use the field text as an API prompt. The macOS clipboard may sync with other devices.
- Slashy is optional and off after setup. In **Dictation & Prose API**, turn off Type what I say first. Use your own key for the current session. Enabling automatic rewrites sends completed transcripts and applicable context to Slashy and may incur charges. The manual edit button can also use a separately configured local connector. Never share keys or private examples in the source folder.
- For a controlled check, choose **Test on this Mac** in Prose. That separate test uses a temporary TextEdit document and inserts only a fixed phrase. It does not send audio or text to a provider.

## Update or remove

Switch away from the Prose input source and quit Prose Bar. Open the new **Install.command** to update. The installer preserves the previous app when replacing it. To remove, open **Uninstall.command** and remove the input source from Keyboard settings. The removal script preserves a recovery copy, settings and downloaded speech models. You can remove the Speech subfolder inside **~/Library/Application Support/Prose Bar** if you no longer need the model.

## Verification

In a disposable Apple silicon macOS session, run `bash mac/build.sh` to build and run local editor, IMK adapter, selection race, layout, API fixture and packaging checks. The API tests use simulated transports. Run `"mac/build/Prose Bar.app/Contents/MacOS/ProseBar" --stream-check` for a separate in-memory speech check. This downloads the Parakeet model if absent and uses a local synthetic voice. It requires a streaming partial, the expected five words, exact app insertion, and a clipboard fallback when the selection changes. It reports elapsed milliseconds. This check cannot establish conversational accuracy or performance in other apps.

For a live compatibility run on a clean Mac, confirm normal keyboard typing, an unchanged caret, a selection change, an app switch, undo, interruption and permission denial. Check the first and last word in both a cold and a warm take. Never test in a real conversation. A successful build alone does not verify any of these interactions.
