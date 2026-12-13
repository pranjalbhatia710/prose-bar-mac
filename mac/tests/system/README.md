# Hosted input source check

The hosted installer check calls `SystemCheck.observe(sourceID:)` after opening the installed app, while its input server is running. It uses a blank native text view in the separate installer process. No additional launcher is needed. The checks run only inside the hosted repository job.

## Reading the output

* The current keyboard must appear in the enabled list. This control detects a broken lookup. The new source must appear in the installed list.
* `enabled=false` means the runner lists the source as installed but excludes it from enabled keyboards. This blocks normal selection.
* `offered to blank field` reports what the text view's input context lists while the window is key and the view is first responder. The result is unknown if the current keyboard cannot also be verified in that context within two seconds.
* The check reports `UNSUPPORTED` for live IMK delivery. It never enables or selects a keyboard and never sends a key. A keyboard change or any text appearing in the blank fixture fails the check.

The macOS 26.5 SDK's `TextInputSources.h` describes the two list modes under `TISCreateInputSourceList` and requires enablement before `TISSelectInputSource`. [Apple's input source settings guide](https://support.apple.com/en-eg/guide/mac-help/mchl84525d76/mac) explains how people enable sources. [Apple's AppKit reference](https://developer.apple.com/documentation/appkit/nstextinputcontext/keyboardinputsources) describes the available sources for a text context. [Keyman documented an approval prompt on macOS 26](https://github.com/keymanapp/keyman/issues/16704) when trying to enable its own input method. That report motivates avoiding the enable call. It does not establish that this app displayed a prompt.

## What would establish delivery

A separate attended check requires a person to approve, enable and select Prose in an isolated macOS session. Use **Test on this Mac** with the disposable TextEdit example, then **Test insertion**. Verify exactly one copy of the fixed phrase after the marker, native undo, refusal with a nonempty selection and restoration of the prior keyboard. No microphone or personal writing is needed. The [two-process fixture](../outside/README.md) checks routing faults independently through a controlled transport.
