# Prose for Windows

A native scratchpad with three separate windows for a message, an email and a note. Each has its own draft and Undo history. The app only writes into its own fields. To use your words in another app, copy them and paste them yourself.

## First try

1. Extract the entire Windows ZIP. Keep the `decoder` folder beside **ProseWindows.exe**. Open the app on x64 Windows with .NET Framework 4.8. The first launch offers **Download and use** for Parakeet or **Start typing**. Press **F4** to reopen settings.
2. Type “I might be free Friday.” in **Reply**. Select “Friday” and press **F2**.
3. In **Review**, type or paste “Friday after six”. Check the highlighted words above. Press **Ctrl+Enter** to replace just those words. Press **Ctrl+Z** while still in Reply to undo the insertion. The guarded undo returns the draft to Review if it is still empty.
4. Press **F2** again, type a draft and switch to **Email**. Return to **Message**. The draft is still there, but the target has been released. Choose a new spot and press **F2** or use **Copy draft**.
5. Use **Copy body** to take a finished reply elsewhere. Copy a subject or title separately. Closing a window discards its contents.

## Try one small style change

In **Message** or **Email**, select a destination and press **F2**. Type `i just wanted to let you know that i will send the revised drawings by noon on Tuesday` into **Review**. Your draft stays exactly as typed until you choose **Style** or press **F6**.

| Window | Preview after F6 |
| --- | --- |
| Message | `i'll send the revised drawings by noon on Tuesday` |
| Email | `I will send the revised drawings by noon on Tuesday.` |

This rule works on one line beginning with “I will” or “i will”. It can also remove one opening “I just wanted to let you know that”, “I wanted to let you know that” or “Just wanted to let you know that” immediately before those words. It leaves intervening conditions or uncertainty alone. Message contracts the opening before a familiar verb such as “send” or “bring”. It keeps the author’s case and leaves “will not” and “I will my house to Jo” alone. Email capitalizes the first pronoun and adds a period after a plain final word when appropriate. Existing punctuation, names, times and the rest of the wording stay intact. Notes and Quick Review have no style control.

Press **F6** again to restore your draft and its selection. Editing a preview closes it and makes the new wording your draft. **Ctrl+Enter** still requires a valid insertion target. After insertion, **Ctrl+Z** at that same caret restores the prior destination and returns the original draft to an empty Review. If you edited the preview, Undo returns the edited wording.

## Write from another app

Open **Speech** with **F4** and choose **Enable this session** beside **Quick Review**. Windows reserves **Ctrl+Alt+Space** until you turn it off or close the last Prose editor. If another app has the shortcut, setup explains the conflict. Leave at least one Prose editor open.

1. Switch to the app you are writing in. Press **Ctrl+Alt+Space** to open Quick Review on that display. The microphone stays off.
2. Type or press **F8** or the shortcut again to dictate. Use the same key to finish. Review the actual words, especially dates, names and promises.
3. Press **Ctrl+Enter** or choose **Copy and hide**. Prose copies the draft, clears the panel and asks Windows to return to the original window. Check that the right app and field are active before pasting with **Ctrl+V**. If Windows declines the focus request, switch back yourself.
4. Press **Esc** to cancel and keep the draft. Switching away also cancels any take and hides the panel. The next invocation reopens the unsent draft, even from a different app. A failed copy leaves the panel open.

Quick Review has its own draft. It never reads another window’s title, text, keyboard input or selection, and it never inserts or sends anything there. Windows handles the [registered shortcut](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-registerhotkey). Prose keeps only the window, thread and process identifiers while the panel is open for a [best-effort focus return](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setforegroundwindow). It does not inspect the clipboard. Windows history and sync can retain text you explicitly copy. Disabling the shortcut keeps the draft in memory until you close Prose.

## Keyboard

| Shortcut | Action inside Prose |
| --- | --- |
| Ctrl+1, Ctrl+2, Ctrl+3 | Open or switch to Message, Email or Notes |
| Tab, Shift+Tab | Move between the fields |
| F2 | Bind the current caret or selection and move to Review |
| F4 | Choose speech and enable or disable the Quick Review shortcut |
| F6 | Preview or restore a narrow change in Message or Email Review |
| F8 | Dictate one phrase or finish listening, when local speech is available |
| Ctrl+Enter | Insert the draft into the checked target once |
| Ctrl+Z | Use the focused field’s native Undo |
| Esc | Cancel speech startup or a take and release the target, keeping typed text |
| Ctrl+Alt+C | Copy the review draft |
| Ctrl+Shift+C | Copy the main writing field |

The conversation label is for reference. Email subjects and note titles accept a single line. If the field, text, caret or window changes, check the retained draft and set a fresh target. If an edit could not be verified, inspect the field before trying again.

## Choose local speech

**Parakeet is the recommended optional download.** Open **Speech** with **F4** and choose **Download and use** next to Parakeet. Setup checks the files, loads the local engine and selects it for all three windows. It never opens the microphone. You can cancel the download or keep typing without installing any model.

| Engine | Setup | Recording |
| --- | --- | --- |
| Parakeet TDT v3 | About 671 MB for x64 Windows. Requires the packaged `decoder` folder. | Press F8 to start and again to finish. The engine stays loaded until you switch or quit. |
| Whisper Small English | About 198 MB for x64 Windows. A smaller English-only download. | Press F8 to start and again to finish. The engine loads for each take. |
| Windows speech | The default uses an installed [Windows desktop speech recognizer](https://learn.microsoft.com/en-us/dotnet/api/system.speech.recognition.speechrecognitionengine?view=netframework-4.8.1). Prose prefers the display language, then the first installed speech pack. | Press F8 and speak a short phrase. Pause to finish or press F8. |

When you reopen Prose with Parakeet selected and its files installed, it starts loading locally while you type. No download or microphone access occurs at launch. You can look at **F4** settings while it loads. **Esc** in the editor cancels startup. After a cancellation, **F8** begins recording and loads the engine in parallel. A short first take can still finish before the model is ready. Quitting or switching engines releases the worker.

Click in your message or select the words to replace before pressing **F8**. The microphone requires Windows permission. A take is limited to 45 seconds. **Esc** cancels. Check names, dates, negations and commitments in **Review** before inserting. Prose never sends a message.

If an engine is unavailable or verification fails, press **F4** and choose **Verify and use** to check and repair the files, or switch to another engine. A missing or blocked component leaves typing available. Reinstalling may require the full download. The app does not change Windows security settings.

## Privacy and storage

Prose opens the microphone only when you start dictation. The two downloadable engines receive audio from an in-memory recording buffer through a local process pipe. Prose does not save recordings or drafts to disk or send them to a transcription service. Optional setup uses HTTPS downloads from Hugging Face and GitHub. No account, key or model API is used. Windows clipboard history or sync can keep a copy of text you explicitly copy. Closing an editor discards its writing. The close button in Quick Review hides the panel and keeps its draft until you copy it, clear it or quit Prose.

Your engine choice and optional files live under `%LOCALAPPDATA%\Prose\Windows`. To reclaim space, switch to Windows speech, exit Prose and remove either `parakeet-v3-int8` or `whisper-1.9.2-small-en-q5_1`. Removing `speech-choice.txt` and `parakeet-selected.txt` there resets the saved choice.

### Package sources

The release ZIP includes the local Parakeet decoder and its libraries. It contains no model weights. The [sherpa-onnx 2.0.4 package](https://www.nuget.org/packages/org.k2fsa.sherpa.onnx/2.0.4) and [x64 native library package](https://www.nuget.org/packages/org.k2fsa.sherpa.onnx.runtime.win-x64/2.0.4) are pinned by SHA-512. See `decoder/Sources.txt` and the accompanying Apache and MIT license and notice files for the sherpa-onnx and ONNX Runtime components.

[NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) is licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Prose uses [csukuangfj’s INT8 ONNX conversion](https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/tree/ed5d745623472f97cfc2e6c2916ee248798fc5a8). Setup verifies the four files against pinned sizes and SHA-256 values. The worker checks the model and native libraries before loading.

Whisper setup downloads the CPU archive and quantized English model directly. Before the first take in a session Prose rechecks both files and extracts the runtime. It holds Windows read locks on the archive, weights, executable and libraries until you switch engines or exit.

| Component | Origin and license | Pinned SHA-256 |
| --- | --- | --- |
| whisper.cpp v1.9.2, Windows x64 CPU | [Release archive and digest](https://github.com/ggml-org/whisper.cpp/releases/expanded_assets/v1.9.2), [MIT, ggml authors](https://github.com/ggml-org/whisper.cpp/blob/v1.9.2/LICENSE) | `49dcc16de826f20bd53d44f947a1ae49dfa81f86cad67a64d80820cb192d674a` |
| Whisper Small English, Q5_1, 190,098,681 bytes | [Pinned model](https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small.en-q5_1.bin), [MIT, OpenAI](https://github.com/openai/whisper/blob/main/LICENSE) | `bfdff4894dcb76bbf647d56263ea2a96645423f1669176f4844a1bf8e478ad30` |

## Reproduce the native checks

From a source checkout, run the following command in PowerShell on a disposable Windows machine. It builds the editor in `windows/out` and runs the hardware-free checks. The plain source build provides Windows speech and optional Whisper. Packaging the Parakeet worker is a separate hosted-runner step shown below.

```powershell
./windows/build.ps1 -Test
```

The script invokes the installed .NET Framework compiler. The executable’s `--test` mode opens three real app windows with invented text. It uses the same command handler as the keyboard shortcuts and checks actual focused controls, text, native [replacement](https://learn.microsoft.com/en-us/windows/win32/controls/em-replacesel) and Undo. It also changes the selection during final focus, switches windows with matching text, restores a moved caret, tries a password-marked field, exercises length and line limits, and checks recovery. It never uses the microphone or the clipboard.

Read `windows/out/evidence/results.json` for the outcome and the available speech runtime. The PNGs are [captures of the visible client controls](https://learn.microsoft.com/en-us/dotnet/api/system.windows.forms.control.drawtobitmap?view=netframework-4.8.1) rendered by Windows Forms. They exclude the desktop and other apps. On a noninteractive Windows station with no foreground window the checks still require the active native window and the focused child on the same UI thread. The report records whether the station was interactive and whether the first window had foreground status.

The checks dispatch commands directly. To check physical keys and the mouse, repeat the first try in person, speak an invented phrase with F8, cancel a second take with Esc and paste a deliberately copied phrase into a blank local document. Third-party insertion and microphone permissions are outside the automated checks.

On a GitHub-hosted Windows runner, `-Test` also checks character-by-character input, both F6 previews and exact restoration, insertion and Undo, manual changes, a moved selection and an edit during the final focus change. The `styleChecked` field in `results.json` indicates whether this hosted-only suite finished.

## Check Quick Review on a hosted runner

```powershell
./windows/build.ps1 -Test -QuickCheck
```

Only a disposable GitHub-hosted Windows runner can use `-QuickCheck`. The test launches a second native process containing invented text. It checks actual shortcut registration and a conflict, then calls the shortcut handler directly. It requires the other process to regain foreground focus after Esc and after explicit confirmation. The child reports whether its own text changed. The test also checks draft retention, a failed copy, an expired confirmation and shortcut release.

These first checks use an in-memory copy target. The release workflow sets `PROSE_QUICK_PASTE=public` for an isolated clipboard check. It skips an occupied clipboard. Otherwise, Quick Review copies a fixed sentence, returns focus, and a second native test process explicitly pastes and undoes the replacement. The check verifies ownership and the clipboard sequence before cleanup. No microphone or global keystrokes are involved. Inspect `windows/out/evidence/quick.json` and `09-quick-review.png`. For a manual check, use a blank local document, verify that the first hotkey press leaves the microphone off, cancel a draft and reopen it, then confirm. Verify the document stays unchanged until you paste.

## Inspect the synthetic speech test

`-Test` also writes `windows/out/evidence/speech.json`. With a compatible English recognizer and voice, Windows [synthesizes a WAV stream in memory](https://learn.microsoft.com/en-us/dotnet/api/system.speech.synthesis.speechsynthesizer.setoutputtowavestream?view=netframework-4.8.1) for each of two phrases. Neither a microphone nor a speaker is used.

> I might be free Friday after six.
>
> I might not be free Friday after six.

Both Windows speech clips use the same open dictation grammar, completion callback and Review box as F8. The test inserts and undoes each returned transcript in an app-owned fixture. It never substitutes the expected words. Review the actual transcript, word-edit distance, whether the literal word “not” was present, and the insertion and Undo flags. The count ignores punctuation and case and treats “6” and “six” as different. Elapsed time covers recognizer creation through the return to Review, excluding synthesis.

A successful editor check alone says nothing about recognition accuracy. The speech report distinguishes measured results, missing components, errors and an incomplete run. Two synthesized samples cannot measure live dictation, accents or performance in noise.

## Compare three engines on recorded speech

Use a disposable GitHub-hosted Windows runner with a 19-minute job limit. From the source root, stage the pinned public recordings using the repository’s [EdAcc fetcher](https://github.com/pranjalbhatia710/prose-bar-mac/blob/codex/main/benchmarks/fetch_accents.py) and run the comparison in PowerShell.

```powershell
$env:PROSE_ACCENT_DIR = Join-Path $env:RUNNER_TEMP 'prose-accents'
python benchmarks/fetch_accents.py $env:PROSE_ACCENT_DIR
if ($LASTEXITCODE -ne 0) { throw 'Fixture verification failed.' }
./windows/build.ps1 -Test -Accent -InstallWhisper -InstallParakeet
```

The Parakeet flag first packages the verified decoder in `windows/out/decoder`. Model downloads use temporary runner storage. Omit both installation flags to run only the Windows recognizer. The report at `windows/out/evidence/accents.json` contains public clip IDs, speaker-provided accent descriptions, scores and timings. Keep the input WAVs and reference manifest on the disposable runner. No raw speech, references or recognized words are exported in this report.

Sixteen different English turns from eight people give 167 reference words. Each person contributes a slower and a faster turn. All engines receive the same complete clips in the same order without the references. Each final is checked by inserting and undoing it in an app-owned field. Word error rate is total word edits divided by 167. The swapped control scores the same transcripts against each speaker’s other reference. A missing final costs one deletion per reference word and marks that engine incomplete. Inspect the report even after a nonzero exit.

The required engine is Parakeet when its installation flag is present, then Whisper if that is the only requested model. It must return all 16 finals, pass every insertion and Undo check and make fewer word errors than both Windows speech and the swapped control. An incomplete Windows baseline remains visible as a failed control. When testing Windows alone, missing any final fails the run.

Timing covers the full in-memory WAV through arrival in Review. It excludes downloading, reading the recording, microphone capture and insertion. The test closes the initially loaded Parakeet worker before measuring the first clip. The first call includes a new worker launch. The next 15 reuse that worker. Whisper launches on every clip with verification and extraction on its first call. The median covers all 16 attempts, the warm median excludes the first, and the nearest-rank 95th percentile here is the maximum. These times cannot be compared directly with streaming Stop latency on Mac.

Whisper uses its full audio context. In a separate test on these same clips, [reducing its context](https://github.com/ggml-org/whisper.cpp/blob/v1.9.2/src/whisper.cpp#L2197-L2211) shortened median processing time from about 8.0 to 2.2 seconds but increased word edits from 48 to 58. Those times came from separate runner sessions. A single speaker per description cannot establish performance across an accent or a causal effect of speed.

See the [test design and limits](https://github.com/pranjalbhatia710/prose-bar-mac/blob/codex/main/benchmarks/README.md). The recordings come from Sanabria et al., [The Edinburgh International Accents of English Corpus](https://doi.org/10.7488/ds/7914), University of Edinburgh, via the [pinned test subset](https://huggingface.co/datasets/abdsha12345/english-asr-testsets/tree/ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5). This selection pairs and reorders 16 test clips. The selected EdAcc descriptions are credited under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

## Capture a silent speech demo

On the disposable Windows runner, add `-Spoken` to the comparison command above. Keep the model in temporary storage until the demo finishes.

```powershell
./windows/build.ps1 -Test -Demo -Accent -InstallWhisper -InstallParakeet -Spoken
```

The Windows synthesizer speaks “I might be free Friday after six.” into memory at rate +2. The app feeds those samples at their recorded pace and waits for the local Parakeet decoder. It displays the reference during input and the returned words in **Review**. Approval and Undo use the same command handlers as the keyboard. No microphone, speaker or audio file is involved.

The script refuses to insert if the transcript differs after ignoring case, punctuation and the written forms “six”, “6” or “6:00”, or if decoding takes 20 seconds or more. This check needs the known demo phrase. With your own speech, check the returned words yourself.

`windows/out/spoken/frames.json` records the synthetic transcript, separate preparation and decoding timings, the approval and Undo checks and capture times for the silent frames. The frames begin after local model preparation. They show a scripted approval, without a person reviewing or speaking.

## Capture the typing demo

```powershell
./windows/build.ps1 -Test -Demo
```

The executable’s `--demo` mode uses the same longer sentence as Prose Pad on Mac. It requires an exact, complete preview on each captured review frame, with the animated mark separate from the text. It delivers one scripted [Windows character message](https://learn.microsoft.com/en-us/windows/win32/inputdev/wm-char) at a time to the focused native Review field. It shows insertion, Undo, a refusal after the email selection moves and correction by selecting the intended words again. It checks the exact text at each step. The demo is silent and labeled as synthetic typing.

The app records only its own client controls in `windows/out/demo/`. The PNGs are paired with monotonic elapsed milliseconds in `frames.json`. The [FFmpeg concat file](https://ffmpeg.org/ffmpeg-all.html#concat-1) records the actual intervals, including reading pauses. If FFmpeg is already available in your Windows test environment, render the timed sequence with this optional command from the repository root.

```powershell
ffmpeg -f concat -safe 1 -i windows/out/demo/frames.ffconcat -vf "fps=30,format=yuv420p" -an -c:v libx264 -crf 16 -movflags +faststart windows/out/windows-typing.mp4
```

The frame rate sets the playback sampling. The typing speed is scripted and is not a measurement of recognition latency.
