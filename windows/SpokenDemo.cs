using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
#if LOCAL_SPEECH
using System.Speech.AudioFormat;
using System.Speech.Synthesis;
#endif

namespace ProseWindows
{
    internal sealed partial class Writer
    {
        internal void LabelSpokenFixture(bool reading)
        {
            if (!Program.IsFixture || !workspace.Demonstrating)
                throw new InvalidOperationException("Expected a scripted speech fixture.");
            microphone.Enabled = true;
            speechLabel.SetBounds(31, 65, 350, 19);
            speechLabel.Text = reading ? "LibriSpeech  /  local Parakeet" : "Synthesized voice  /  local Parakeet";
            Say("Only the highlighted words will change after approval.", false);
        }
    }

    internal sealed partial class Demo
    {
        internal const string Reference = "Oh no, I'm quite sure he didn't.";

        // This CI-only path accepts a pinned public reading or the pinned synthesized take.
        internal static byte[] ReadingPcm(bool fast = false)
        {
            string path = Path.Combine(Environment.GetEnvironmentVariable("RUNNER_TEMP"),
                fast ? "Prose-pace.wav" : "LibriSpeech-1272-135031-0018.wav");
            Assert(new FileInfo(path).Length == (fast ? 147166 : 78282), "Unexpected public speech length.");
            byte[] wav = File.ReadAllBytes(path);
            using (var hash = System.Security.Cryptography.SHA256.Create())
                Assert(BitConverter.ToString(hash.ComputeHash(wav)).Replace("-", "").ToLowerInvariant() ==
                    (fast ? "cddf196aef59a82d875e4d84615f0fd0407f722ec332ee71641c2f41ab75b96b" :
                     "43f9d0d754b72676c8066a2e5652d5cf951f4b97dbfbca87a4320e650de09f0d"), "Wrong public reading.");
            byte[] pcm = new byte[wav.Length - 44];
            Buffer.BlockCopy(wav,44,pcm,0,pcm.Length);
            return pcm;
        }

        private byte[] Synthesize()
        {
#if LOCAL_SPEECH
            CultureInfo english = CultureInfo.GetCultureInfo("en-US");
            using (SpeechSynthesizer synth = new SpeechSynthesizer())
            using (MemoryStream stream = new MemoryStream())
            {
                string selected = null;
                foreach (InstalledVoice voice in synth.GetInstalledVoices(english))
                {
                    if (voice.Enabled) { selected = voice.VoiceInfo.Name; break; }
                }
                Assert(selected != null, "An installed US English voice is required.");
                synth.SelectVoice(selected);
                synth.Rate = 2;
                recording.voiceRate = synth.Rate;
                recording.voiceLocale = synth.Voice.Culture.Name;
                synth.SetOutputToAudioStream(stream, new SpeechAudioFormatInfo(
                    16000, AudioBitsPerSample.Sixteen, AudioChannel.Mono));
                synth.Speak(Phrase);
                synth.SetOutputToNull();
                Assert(stream.Length >= 6400 && stream.Length <= 8 * 32000 && stream.Length % 2 == 0,
                    "Expected a short 16 kHz mono voice fixture.");
                return stream.ToArray();
            }
#else
            throw new PlatformNotSupportedException("Windows desktop synthesis is required.");
#endif
        }

        internal static bool MatchesSpokenPhrase(string transcript)
        {
            ProbeTake comparison = new ProbeTake {
                reference = Phrase,
                transcript = Regex.Replace(transcript, @"\b6(?::00)?\b", "six")
            };
            SpeechProbe.Score(comparison);
            return comparison.normalizedExact;
        }

        private IEnumerable<Beat> SpokenSteps(Writer window)
        {
            recording.label = "Synthesized voice  /  local Parakeet";
            recording.source = "Silent Windows client captures. A local en-US synthesizer supplies paced PCM. Parakeet decodes the entire take. Review, approval and Undo are scripted. No microphone or audio file.";
            Assert(Program.IsFixture && Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") == "github-hosted" &&
                Environment.GetEnvironmentVariable("RUNNER_OS") == "Windows" && Parakeet.IsInstalled,
                "Stage the verified Parakeet package and weights on the disposable Windows runner first.");
            if (reading)
            {
                recording.label = "LibriSpeech  /  local Parakeet";
                recording.source = "Native Windows app captures and a public spoken clip through the packaged decoder. Scripted review and Undo. No microphone or external editor.";
                recording.sample = Reference;
            }
            if (pace)
            {
                recording.label = "235 wpm  /  Email";
                recording.source = "Timed WinForms captures. Two scripted F8 commands around a paced synthetic voice. Packaged Parakeet, F6 for Email style, explicit approval and Undo. No microphone or external editor.";
                recording.sample = OriginalDraft;
            }
            workspace.SetFixtureChoice(SpeechChoice.Parakeet);
            Stopwatch loading = Stopwatch.StartNew();
            using (CancellationTokenSource setup = new CancellationTokenSource(40000))
            {
                Task ready = Task.Run(() => Parakeet.Prepare(setup.Token));
                while (!ready.IsCompleted)
                {
                    Application.DoEvents();
                    if (!ready.IsCompleted) Thread.Sleep(8);
                }
                ready.GetAwaiter().GetResult();
            }
            recording.prepareMs = loading.ElapsedMilliseconds;
            byte[] pcm = reading || pace ? ReadingPcm(pace) : Synthesize();
            try
            {
                recording.voiceMs = (pcm.Length + 31) / 32;
                string selection = pace ? "I’ll check and get back to you." : reading ? "A line from the reading." : Placeholder;
                window.Heading.Text = pace ? "Revised drawings" : reading ? "Book club" : "Friday plans with Jo";
                window.Body.Text = selection;
                WindowChecks.Focus(window, window.Body, 0, selection.Length);
                window.LabelSpokenFixture(reading);
                yield return new Beat(window, "voice-target", 1050);

                // The only substitution is the microphone. Feed the production
                // assembler at the 16 kHz block boundaries, using the real F8
                // command route, level meter, completion checks and focus guard.
                window.TestCommand(Keys.F8);
                WaveCapture.Take device = window.FixtureTake;
                Assert(device != null && window.HasTarget && window.InScope(window.Review) &&
                    window.Review.TextLength == 0, "First F8 did not pin the selection.");
                recording.voiceStartMs = clock.ElapsedMilliseconds;
                Stopwatch speaking = Stopwatch.StartNew();
                for (int offset = 0; offset < pcm.Length; offset += WaveCapture.Block)
                {
                    int count = Math.Min(WaveCapture.Block,pcm.Length-offset);
                    int due = (offset+count+31)/32;
                    while (speaking.ElapsedMilliseconds < due)
                        yield return new Beat(window,"voice-speaking",Math.Max(1,Math.Min(17,due-(int)speaking.ElapsedMilliseconds)));
                    device.Append(pcm,offset,count,offset+count == pcm.Length);
                }
                byte[] assembled = device.Finish();
                try
                {
                    Assert(assembled.Length == pcm.Length+44, "An audio block was lost.");
                    for (int i=0; i<pcm.Length; i++)
                        Assert(assembled[i+44] == pcm[i], "The capture path changed audio.");
                }
                finally { Array.Clear(assembled,0,assembled.Length); }
                Assert(window.Review.TextLength == 0 && window.Body.Text == selection, "Premature write.");
                recording.deadlineMs = 20000;
                Stopwatch decoding = Stopwatch.StartNew();
                window.TestCommand(Keys.F8);
                do
                {
                    Assert(decoding.ElapsedMilliseconds < recording.deadlineMs, "Second F8 exceeded the deadline.");
                    yield return new Beat(window,"voice-decoding",17);
                } while (window.FixtureBusy);
                recording.decodeMs = decoding.ElapsedMilliseconds;
                Assert(!window.HasHeldTake, "Review target went stale during capture.");
                string transcript = window.Review.Text;
                var reference = new ProbeTake { reference = recording.sample, transcript = transcript };
                SpeechProbe.Score(reference);
                if (reading) recording.readingTranscript = transcript;
                else recording.syntheticTranscript = transcript;
                Assert(recording.decodeMs < recording.deadlineMs && window.HasTarget &&
                    window.Body.Text == selection && (reading || pace ? reference.normalizedExact : MatchesSpokenPhrase(transcript)),
                    "The returned speech text or its deadline failed verification. No insertion was attempted.");
                yield return new Beat(window, "voice-review", 1950);
                // Confirm only after rereading the actual transcript and the target.
                Assert(window.InScope(window.Review) && window.Review.Text == transcript &&
                    window.Body.Text == selection, "The review changed before approval.");
                string expected = transcript;
                if (pace)
                {
                    window.TestCommand(Keys.F6);
                    expected = FormalDraft;
                    Assert(window.StyleActive && window.Review.Text == expected && window.Body.Text == selection,
                        "Email preview changed the Tuesday deadline or the original selection.");
                    foreach (Beat step in ReviewFrames(window,"email-style",expected)) yield return step;
                }
                window.TestCommand(Confirm);
                recording.approved = window.Applied && window.Body.Text == expected &&
                    window.Review.TextLength == 0 && window.Body.CanUndo;
                Assert(recording.approved, "The spoken replacement did not verify.");
                yield return new Beat(window, "voice-approved", 1580);
                window.TestCommand(Keys.Control | Keys.Z);
                recording.undoVerified = window.Body.Text == selection && window.Review.Text == transcript;
                Assert(recording.undoVerified, "Undo did not restore the original and the reviewed transcript.");
                yield return new Beat(window, "voice-undo", 1600);
            }
            finally
            {
                Array.Clear(pcm, 0, pcm.Length);
            }
        }
    }
}
