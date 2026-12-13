# Prose for Windows

A native scratchpad with three separate windows for a message, an email and a note. Each has its own draft and Undo history. The app only writes into its own fields. To use your words in another app, copy them and paste them yourself.

## First try

1. Open **ProseWindows.exe** on Windows with .NET Framework 4.8. If working from source, run `./windows/build.ps1` in PowerShell from the repository root. Open the executable in `windows/out`.
2. Type “I might be free Friday.” in **Reply**. Select “Friday” and press **F2**.
3. In **Review**, type or paste “Friday after six”. Check the highlighted words above. Press **Ctrl+Enter** to replace just those words. Press **Ctrl+Z** while still in Reply to undo the insertion. The guarded undo returns the draft to Review if it is still empty.
4. Press **F2** again, type a draft and switch to **Email**. Return to **Message**. The draft is still there, but the target has been released. Choose a new spot and press **F2** or use **Copy draft**.
5. Use **Copy body** to take a finished reply elsewhere. Copy a subject or title separately. Closing a window discards its contents.

## Keyboard

| Shortcut | Action inside Prose |
| --- | --- |
| Ctrl+1, Ctrl+2, Ctrl+3 | Open or switch to Message, Email or Notes |
| Tab, Shift+Tab | Move between the fields |
| F2 | Bind the current caret or selection and move to Review |
| F8 | Dictate one phrase or finish listening, when local speech is available |
| Ctrl+Enter | Insert the draft into the checked target once |
| Ctrl+Z | Use the focused field’s native Undo |
| Esc | Cancel listening and release the target, keeping typed text |
| Ctrl+Alt+C | Copy the review draft |
| Ctrl+Shift+C | Copy the main writing field |

The conversation label is for reference. Email subjects and note titles accept a single line. If the field, text, caret or window changes, check the retained draft and set a fresh target. If an edit could not be verified, inspect the field before trying again.

## Speech and privacy

**F8** uses an installed [Windows desktop speech recognizer](https://learn.microsoft.com/en-us/dotnet/api/system.speech.recognition.speechrecognitionengine?view=netframework-4.8.1) in the app process. Use an available microphone and a Windows desktop speech language pack. The app prefers the recognizer matching the Windows display language, otherwise the first installed recognizer. Speak a short phrase and pause. F8 also requests a stop. After 45 seconds the app asks the recognizer to finish. An unanswered stop request cancels the take after another five seconds. Recognized words are appended to Review. Check names, dates and commitments before inserting.

Speech can be unavailable on Windows Server or systems missing the desktop runtime, a compatible speech pack or microphone access. Manual input remains available. This Windows preview has no bundled model, accent benchmark or connection to the Mac speech engine.

Prose has no network client, account, key, global keyboard hook or automatic clipboard writes. During normal use the app does not save your writing or recordings to disk. Windows clipboard history or sync can keep text you choose to copy. Avoid sensitive text. There is no autosave.

## Reproduce the native checks

On a disposable Windows machine, from the source repository root, run the following command in PowerShell.

```powershell
./windows/build.ps1 -Test
```

The script invokes the installed .NET Framework compiler. The executable’s `--test` mode opens three real app windows with invented text. It uses the same command handler as the keyboard shortcuts and checks actual focused controls, text, native [replacement](https://learn.microsoft.com/en-us/windows/win32/controls/em-replacesel) and Undo. It also changes the selection during final focus, switches windows with matching text, restores a moved caret, tries a password-marked field, exercises length and line limits, and checks recovery. It never uses the microphone or the clipboard.

Read `windows/out/evidence/results.json` for the outcome and the available speech runtime. The PNGs are [captures of the visible client controls](https://learn.microsoft.com/en-us/dotnet/api/system.windows.forms.control.drawtobitmap?view=netframework-4.8.1) rendered by Windows Forms. They exclude the desktop and other apps. On a noninteractive Windows station with no foreground window the checks still require the active native window and the focused child on the same UI thread. The report records whether the station was interactive and whether the first window had foreground status.

The checks dispatch commands directly. To check physical keys and the mouse, repeat the first try in person, speak an invented phrase with F8, cancel a second take with Esc and paste a deliberately copied phrase into a blank local document. Third-party insertion and microphone permissions are outside the automated checks.

## Inspect the synthetic speech test

`-Test` also writes `windows/out/evidence/speech.json`. With a compatible English recognizer and voice, Windows [synthesizes a WAV stream in memory](https://learn.microsoft.com/en-us/dotnet/api/system.speech.synthesis.speechsynthesizer.setoutputtowavestream?view=netframework-4.8.1) for each of two phrases. Neither a microphone nor a speaker is used.

> I might be free Friday after six.
>
> I might not be free Friday after six.

Both clips use the same open dictation grammar, completion callback and Review box as F8. The test inserts and undoes each returned transcript in an app-owned fixture. It never substitutes the expected words. Review the actual transcript, word-edit distance, whether the literal word “not” was present, and the insertion and Undo flags. The count ignores punctuation and case and treats “6” and “six” as different. Elapsed time covers recognizer creation through the return to Review, excluding synthesis.

A successful editor check alone says nothing about recognition accuracy. The speech report distinguishes measured results, missing components, errors and an incomplete run. Two synthesized samples cannot measure live dictation, accents or performance in noise.

## Capture the typing demo

```powershell
./windows/build.ps1 -Test -Demo
```

The executable’s `--demo` mode uses the same sentence in Message and Email. It delivers one scripted [Windows character message](https://learn.microsoft.com/en-us/windows/win32/inputdev/wm-char) at a time to the focused native Review field. It shows insertion, Undo, a refusal after the email selection moves and correction by selecting the intended words again. It checks the exact text at each step. The demo is silent and labeled as synthetic typing.

The app records only its own client controls in `windows/out/demo/`. The PNGs are paired with monotonic elapsed milliseconds in `frames.json`. The [FFmpeg concat file](https://ffmpeg.org/ffmpeg-all.html#concat-1) records the actual intervals, including reading pauses. If FFmpeg is already available in your Windows test environment, render the timed sequence with this optional command from the repository root.

```powershell
ffmpeg -f concat -safe 1 -i windows/out/demo/frames.ffconcat -vf "fps=30,format=yuv420p" -an -c:v libx264 -crf 16 -movflags +faststart windows/out/windows-typing.mp4
```

The frame rate sets the playback sampling. The typing speed is scripted and is not a measurement of recognition latency.
