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
| F4 | Choose a speech engine or install Whisper on x64 Windows |
| F8 | Dictate one phrase or finish listening, when local speech is available |
| Ctrl+Enter | Insert the draft into the checked target once |
| Ctrl+Z | Use the focused field’s native Undo |
| Esc | Cancel listening and release the target, keeping typed text |
| Ctrl+Alt+C | Copy the review draft |
| Ctrl+Shift+C | Copy the main writing field |

The conversation label is for reference. Email subjects and note titles accept a single line. If the field, text, caret or window changes, check the retained draft and set a fresh target. If an edit could not be verified, inspect the field before trying again.

## Choose local speech

Press **F4** before starting a take. Opening the chooser does not turn on the microphone. You can always type or paste instead.

* **Windows speech** is the default. It uses an installed [Windows desktop speech recognizer](https://learn.microsoft.com/en-us/dotnet/api/system.speech.recognition.speechrecognitionengine?view=netframework-4.8.1) with a dictation grammar. Prose prefers the display language, then the first installed speech pack. Press **F8**, speak a short phrase and pause. F8 also requests a stop. This option requires a compatible installed recognizer and the Windows desktop speech runtime.
* **Whisper Small English** runs on a 64-bit x86 CPU. Choose **Download and use** for the optional one-time setup, about 198 MB. It downloads from GitHub and Hugging Face over HTTPS and checks pinned SHA-256 digests. Press **F8** to record and **F8** again to finish. The engine starts after you stop. It can take several seconds on a CPU. No account, key or model API is used.

For both engines, click in your message or select the words to replace before pressing F8. The microphone requires Windows permission. A take is limited to 45 seconds. **Esc** cancels. Check names, dates, negations and commitments in **Review** before inserting. Prose never sends a message.

If Whisper is unavailable or verification fails, open **F4** and choose **Verify and use** to check and repair the files, or choose **Use Windows**. A missing or blocked component leaves typing available. Reinstalling may require the full download. The app does not change Windows security settings.

## Privacy and storage

Prose opens the microphone only when you start dictation. The Whisper path keeps a fixed in-memory recording buffer, then pipes WAV bytes to the verified local executable over standard input. A temporary folder holds the engine files until you switch engines or exit. Prose does not write recordings or drafts to disk or send them to a transcription service. The optional setup contacts download hosts. Windows clipboard history or sync may keep a copy of text you explicitly copy. Closing a window discards your writing.

Your speech choice and downloaded package live under `%LOCALAPPDATA%\Prose\Windows`. Switch to Windows speech, exit Prose and remove `whisper-1.9.2-small-en-q5_1` from that folder to reclaim space. You can remove `speech-choice.txt` to reset the choice.

### Optional package sources

The Windows executable does not bundle third-party speech binaries or weights. The installer downloads the official CPU archive and the quantized English model directly. Before the first take in a session Prose rechecks both files and extracts the runtime. It holds Windows read locks on the archive, weights, executable and libraries until you switch engines or exit.

| Component | Origin and license | Pinned SHA-256 |
| --- | --- | --- |
| whisper.cpp v1.9.2, Windows x64 CPU | [Release archive and digest](https://github.com/ggml-org/whisper.cpp/releases/expanded_assets/v1.9.2), [MIT, ggml authors](https://github.com/ggml-org/whisper.cpp/blob/v1.9.2/LICENSE) | `49dcc16de826f20bd53d44f947a1ae49dfa81f86cad67a64d80820cb192d674a` |
| Whisper Small English, Q5_1, 190,098,681 bytes | [Pinned model](https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small.en-q5_1.bin), [MIT, OpenAI](https://github.com/openai/whisper/blob/main/LICENSE) | `bfdff4894dcb76bbf647d56263ea2a96645423f1669176f4844a1bf8e478ad30` |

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

Both Windows speech clips use the same open dictation grammar, completion callback and Review box as F8. The test inserts and undoes each returned transcript in an app-owned fixture. It never substitutes the expected words. Review the actual transcript, word-edit distance, whether the literal word “not” was present, and the insertion and Undo flags. The count ignores punctuation and case and treats “6” and “six” as different. Elapsed time covers recognizer creation through the return to Review, excluding synthesis.

A successful editor check alone says nothing about recognition accuracy. The speech report distinguishes measured results, missing components, errors and an incomplete run. Two synthesized samples cannot measure live dictation, accents or performance in noise.

## Compare two engines on recorded speech

Use a disposable GitHub-hosted Windows runner with a 15-minute job limit. From the source root, stage the pinned public recordings using the repository’s [EdAcc fetcher](../benchmarks/fetch_accents.py) and run the comparison in PowerShell.

```powershell
$env:PROSE_ACCENT_DIR = Join-Path $env:RUNNER_TEMP 'prose-accents'
python benchmarks/fetch_accents.py $env:PROSE_ACCENT_DIR
if ($LASTEXITCODE -ne 0) { throw 'Fixture verification failed.' }
./windows/build.ps1 -Test -Accent -InstallWhisper
```

The benchmark downloads its own verified engine and model into runner temporary storage. Omit `-InstallWhisper` to run only the Windows recognizer. The report at `windows/out/evidence/accents.json` contains public clip IDs, speaker-provided accent descriptions, scores and timings. Keep the input WAVs and reference manifest on the disposable runner. No raw speech, references or recognized words are exported in this report.

Sixteen different English turns from eight people give 167 reference words. Each person contributes a slower and a faster turn. Both engines receive the same complete clips in the same order without the references. Each final is checked by inserting and undoing it in an app-owned field. Word error rate is total word edits divided by 167. The swapped control scores the same transcripts against each speaker’s other reference. A missing final costs one deletion per reference word and marks that engine incomplete. Inspect the report even after a nonzero exit.

For the two-engine comparison, Whisper must return all 16 finals, pass every insertion and Undo check and make fewer word errors than both Windows speech and the swapped control. Windows speech can remain a failed control. Its missing words stay in the score and the report explicitly flags the failure. When testing Windows alone, missing any final fails the run.

The short-take experiment uses the [encoder context override](https://github.com/ggml-org/whisper.cpp/blob/v1.9.2/src/whisper.cpp#L2197-L2211). Each encoder position covers 20 ms. Prose adds two seconds to the WAV duration, rounds up to a block of 64 positions and uses at least 256 positions. Recordings over 15 seconds keep the standard full context. Compare `decoder.audioContext` and `finalMs` alongside word edits on identical clip IDs. Lower latency alone does not establish better recognition.

Timing covers the complete in-memory WAV through arrival in Review, including engine launch on every call. The first Whisper call also includes verification and extraction. Per-clip diagnostics report timing, process status and output size without recording text. It excludes downloading, reading the recording and insertion. The median uses the center two observations. The nearest-rank 95th percentile here is the maximum. These times cannot be compared directly with streaming Stop latency on Mac. A result for one speaker cannot establish accuracy across an accent or an effect of speaking speed.

See the [test design and limits](../benchmarks/README.md). The recordings come from Sanabria et al., [The Edinburgh International Accents of English Corpus](https://doi.org/10.7488/ds/7914), University of Edinburgh, via the [pinned test subset](https://huggingface.co/datasets/abdsha12345/english-asr-testsets/tree/ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5). This selection pairs and reorders 16 test clips. The selected EdAcc descriptions are credited under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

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
