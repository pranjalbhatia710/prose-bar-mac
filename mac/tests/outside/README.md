# Outside editor check

Run `bash mac/tests/outside/run.sh` from the checkout root in a disposable GitHub-hosted macOS job with a GUI session. Set a three-minute step timeout. Missing foreground focus or a lost response fails the check.

The script builds the shipping `Insertion.swift` and `Boundary.m` with a test-only `IMKTextInput` adapter. LaunchServices opens a temporary app in the runner’s Applications folder. Its two windows each contain a real `NSTextView` with `🟦 SUN` and a caret after the square. The test reads both documents and each dispatch range independently of Prose’s reported outcome. A second launch tests a changed process with the same app identity.

| Perturbation | Required observation |
| --- | --- |
| Before the process-local opt-in | No adapter query |
| Unchanged caret, then a repeated commit | Window 1 gets `🟦BLUE SUN` once, at UTF-16 offset 2. Window 2 stays unchanged. Native undo restores window 1. |
| Switch to the identical window before commit, inside the selection query or during the final read | Zero dispatches |
| Select `SUN` during the final read | Selection intact, zero dispatches |
| Switch to another instance of the same bundle | Both processes unchanged, zero dispatches |
| Force a window switch **inside the test transport** at delivery | One wrong-window write, uncertain readback, no retry. The log labels this expected failure of prevention `LIMIT`. |

For each window switch, including the forced retarget on delivery, the recipient must record zero text or length requests in window 2. Window 1 must have both kinds of requests to validate the counters. Replies to metadata requests contain no text. The test driver independently inspects both synthetic documents to check for damage.

The transport exchanges synthetic data in a private temporary directory. It derives field identifiers from window numbers and declares document access. The production code checks the actual foreground process, bundle path, opt-in and caret. The opt-in lives only in the test driver. No keyboard, microphone, pasteboard or Accessibility permissions are needed. The script removes the temporary bundle and messages. Each editor has its own 45-second stop.

This does not exercise the system IMK or TIS connection, input-source registration, dictation, a keyboard shortcut, a real conversation or third-party host behavior. The forced misdelivery demonstrates the limit of readback. It supplies no evidence that macOS or a particular editor misroutes writes.
