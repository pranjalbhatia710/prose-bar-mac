# Prose Bar

Dictate a draft, check the words and decide where they go. Prose uses local speech recognition. You can start with a keyboard and a blank document. No account, developer tools or API key required.

[Get the Mac installer](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-Bar.dmg) · [Get the Windows ZIP](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.0/Prose-Windows-Lab.zip) · [Watch the Mac demo](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-tour.mp4)

**Mac 0.6.2 and Windows 0.6.0 are previews.** The Mac apps are ad hoc signed and unnotarized. The Windows executables are unsigned. The operating system may block launch. Check the source and checksums for [Mac](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/SHA256SUMS) or [Windows](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.0/SHA256SUMS) before trusting a download. Keep platform protections enabled. See [Apple’s guidance](https://support.apple.com/en-us/102445) if you see a warning.

| | Mac | Windows |
| --- | --- | --- |
| System | Apple silicon, macOS 14 or later | x64, .NET Framework 4.8 |
| First draft | Open Prose Pad | Open Message, Email or Notes |
| Dictate and stop | ⌥⇧Space | F8 |
| Review a change | ⌘Return | F6 for an opening “I will” |
| Use the result | ⌘Return | Ctrl+Enter |
| Undo in the editor | ⌘Z | Ctrl+Z |
| Another app | Optional Prose keyboard at compatible carets or ⌘V | Quick Review, then Ctrl+V |
| Speech | Live preview and a second pass on the full recording | Full recording after Stop |

## Start on Mac

If you already have Prose Bar, switch to another keyboard, quit Prose Bar and choose **Update** in the new installer. Your settings and speech models stay in place.

1. Open **Prose-Bar.dmg**, then **Install Prose**. Click **Install**. This adds Prose Bar to your own `~/Library/Input Methods` folder and opens setup. You can also add a shortcut to your Applications folder.
2. Choose **Parakeet** for English. The first download includes a streaming model and a final recognizer. Wait for the download to finish. Setup prepares a compact recognizer for replies up to 4.88 seconds and the full recognizer for longer speech. Apple Speech is an optional on-device alternative for US English.
3. Choose **Try microphone**. When the input is ready, the 15-second practice period starts. Say “I might be free Friday after six.” Press **Stop**. Read it back, including “might.” The practice text stays in setup. You can skip the sample.
4. Choose **Type what I say** to keep the final transcript, or **Review local edits** to see suggestions before applying them. Unchanged words can go straight through. Choose **Try Prose Pad** for a private scratchpad.
5. In Prose Pad, choose **Try an example**. Pick **Messages**, then **Review edit**. Look for “by noon on Tuesday.” Choose **Apply edit** and **Undo**. Switch to **Email** and repeat. The strokes move under one complete suggestion while your draft stays untouched.

Try **Dictate** in an empty Pad. As you speak, the preview wraps with the text. The three strokes follow the last word. If the live and final versions disagree about a detail such as “can” and “can’t,” read the highlighted final version and choose **Compare live words**. Switch back with **Show final transcript**, then press **⌘Return** to insert. If the original field loses focus during review, wait for **Copy** to appear and press **⌘Return** again. A shortcut pressed before the switch cannot copy the text. **Discard** clears the take.

## Start on Windows

1. Extract **all** of the ZIP to one folder. Keep `decoder` beside **ProseWindows.exe**. Launch the executable.
2. In the welcome screen, choose **Download and use** for Parakeet or close it to type. Use **F4** to reopen settings. The models and the microphone are optional.
3. Click in the writing field, press **F2** to remember that position or selection, then type or use **F8** to start and stop dictation. Read the result in Review. Press **Ctrl+Enter** to insert, then **Ctrl+Z** in that field to undo.
4. If a late result arrives after you edited Review or changed targets, the new take stays separate. **F9** copies just that take. **Esc** discards it.
5. For another app, enable **Quick Review** for the session with **F4**. Keep an editor open. Switch to the other app and press **Ctrl+Alt+Space**. Use **F8** to dictate, **Ctrl+Enter** to copy and hide, then check the destination and press **Ctrl+V**. Esc hides the panel and retains the draft until you copy it, clear it or quit.

[Windows controls, model choices and privacy](windows/README.md)

## Use another app on Mac

Choose **Enable & select…** during setup if you want direct insertion. If needed, add Prose Bar under English in **System Settings → Keyboard → Text Input → Edit**. Select it in the macOS input menu. This keyboard can access the current field. It ignores ordinary typing. Switch back to your usual keyboard whenever you like.

Start with an empty line in a disposable TextEdit document. Notes, Mail and Messages are also on the built-in list. Press **⌥⇧Space**, speak, then press it again. For other apps installed directly in Applications, bring the app forward and open **Prose → Try direct insertion in [app]**. Toggle it again to remove access. Each supported field still needs to expose a stable identifier, document, caret and range. A browser is a single app for these settings. Sites do not get separate profiles.

When a compatible app reports a stable end-of-line caret, a small preview follows the newest words beside it. This is a temporary overlay. The other app receives only the approved or automatically accepted result. If the two speech passes disagree, **Compare live** shows the provisional words in the same small window. **Show final** returns to the version you can insert or copy. Choose **Edit…** to open the full transcript. If Prose cannot keep a stable position, use the review window and check the field before pasting.

If the shortcut is taken, click the three strokes to start or finish. If the input source is unavailable or a selection changes, look for **Copied** and paste with **⌘V**. If the app cannot confirm a write, check the field first. Prose won’t retry the insertion. Hosts that ignore explicit ranges or reuse field identities cannot be made safe by an input method alone. Leave opt-in off there. Avoid sensitive fields. Compatibility depends on the app and the particular field.

## Privacy and preferences

- Setup leaves cloud editing off. Local Parakeet uses a one-time download and processes speech in memory. The Mac input method checks the active field locally before trying an insertion. The Windows app uses a local decoder process. Clipboard history or sync may retain anything you copy.
- On Mac, **My voice for this app** stores separate settings for each app and writing channel. **Timing & accuracy** lets you compare a take against a reference. Completing setup disables automatic API edits.
- Slashy is optional on Mac. Enabling external rewrites can send finished transcripts and selected context to Slashy and may incur charges. Use only references you have permission to share. Keep keys and private examples out of source folders. The local demonstrations use no paid service.
- Prose never sends a message. Check names, dates, negatives and promises before sending. A recognizer can produce plausible words that change your meaning.

## Update or remove

On Mac, first switch away from the Prose keyboard and quit Prose Bar. Reopen **Install Prose** from the disk image and choose **Update** or **Remove…**. Removal moves the app and shortcut to recovery. Remove the keyboard in System Settings if still listed. Settings and downloaded speech models stay on disk. On Windows, close Prose and remove its extracted folder. See [model locations](windows/README.md#choose-local-speech) to reclaim space.

## Evidence and source

[Mac 0.6.2 results](docs/mac-0.6.2.md) · [Verification and limitations](docs/testing.md) · [Speech comparisons](benchmarks/README.md) · [Held-out protocol](benchmarks/holdout.md) · [Mac reports](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-Checks.zip) · [Windows reports](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.0/Prose-Checks.zip)

[Watch an 18-second reading, including the wait after Stop](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-passage.mp4). [Compare “can” with “can’t” before approval](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-compare.mp4). That example supplies two scripted transcripts and checks a private clipboard. The films use timestamped captures of real app views with scripted actions. Hear the same 235 wpm example in [Prose Pad](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-pace.mp4) and [Windows Email](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.0/Prose-Windows-Pace.mp4). Its voice is [synthesized locally](benchmarks/fast_voice.py). The human readings are LibriSpeech 1272-135031-0018 and 1272-128104-0009, Panayotov et al., [CC BY 4.0](https://www.openslr.org/12/), converted from WAV to AAC. The [EdAcc](https://doi.org/10.7488/ds/7914) comparison uses separate conversational recordings. No desktop, private recordings or messages appear.

To build from source, see [the Mac build](mac/build.sh), [the installer](packaging/dmg.sh) and [Windows build instructions](windows/README.md#reproduce-the-native-checks). The Mac build needs Swift 6.2, the macOS 26 SDK and Python 3. The [Mac release workflow](.github/workflows/mac.yml) also builds the shorter Core ML graph. A source build without that resource uses the full model for every take. The release downloads already contain the applications.
