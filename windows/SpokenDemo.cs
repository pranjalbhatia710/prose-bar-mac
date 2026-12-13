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
        internal void LabelSpokenFixture()
        {
            if (!Program.IsFixture || !workspace.Demonstrating)
                throw new InvalidOperationException("Expected a scripted speech fixture.");
            speechLabel.SetBounds(31, 65, 350, 19);
            speechLabel.Text = "Synthesized voice  /  local Parakeet";
            Say("A synthesized voice will replace only the highlighted words after approval.", false);
        }
    }

    internal sealed partial class Demo
    {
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
            byte[] pcm = Synthesize();
            byte[] buffered = new byte[pcm.Length];
            byte[] sourceWave = null;
            byte[] wave = null;
            try
            {
                recording.voiceMs = (pcm.Length + 31) / 32;
                window.Heading.Text = "Friday plans with Jo";
                window.Body.Text = Placeholder;
                WindowChecks.Focus(window, window.Body, 0, Placeholder.Length);
                window.LabelSpokenFixture();
                yield return new Beat(window, "voice-target", 1050);

                window.TestCommand(Keys.F2);
                Assert(window.HasTarget && window.InScope(window.Review) && window.Review.TextLength == 0,
                    "The spoken take needs an empty Review field and a bound selection.");
                string targetLabel = window.Spot.Text;
                window.Status.Text = "Synthesized input     “" + Phrase + "”";
                // Pace the source bytes at their recorded rate. No playback device is opened.
                int filled = 0;
                sourceWave = WaveCapture.Pack(pcm, pcm.Length);
                window.DemoMark(sourceWave, false);
                Stopwatch speaking = Stopwatch.StartNew();
                do
                {
                    int now = (int)speaking.ElapsedMilliseconds;
                    int available = Math.Min(pcm.Length, now * 32);
                    Buffer.BlockCopy(pcm, filled, buffered, filled, available - filled);
                    filled = available;
                    if (filled == pcm.Length) break;
                    window.Spot.Text = "Voice rate +2     /     " + (now / 1000.0).ToString("0.0", CultureInfo.InvariantCulture) + " s";
                    yield return new Beat(window, "voice-speaking", Math.Max(1, Math.Min(17, recording.voiceMs - now)));
                } while (filled < pcm.Length);

                window.DemoMark(null, true);
                wave = WaveCapture.Pack(buffered, filled);
                window.Spot.Text = targetLabel;
                window.Status.Text = "Transcribing the synthesized take with Parakeet on this PC.";
                recording.deadlineMs = 20000;
                Stopwatch decoding = Stopwatch.StartNew();
                using (CancellationTokenSource deadline = new CancellationTokenSource(recording.deadlineMs))
                {
                    Task<string> job = Task.Run(() => window.DecodeRecording(wave, deadline.Token, null, null));
                    try
                    {
                        do
                        {
                            yield return new Beat(window, "voice-decoding", 17);
                            deadline.Token.ThrowIfCancellationRequested();
                        } while (!job.IsCompleted);
                        window.AppendRecognized(job.GetAwaiter().GetResult());
                    }
                    finally
                    {
                        if (!job.IsCompleted) deadline.Cancel();
                    }
                }
                recording.decodeMs = decoding.ElapsedMilliseconds;
                window.DemoMark(null, false);
                recording.syntheticTranscript = window.Review.Text;
                Assert(recording.decodeMs < recording.deadlineMs && window.HasTarget &&
                    window.Body.Text == Placeholder && MatchesSpokenPhrase(recording.syntheticTranscript),
                    "The returned speech text or its deadline failed verification. No insertion was attempted.");
                yield return new Beat(window, "voice-review", 1950);
                // Confirm only after rereading the actual transcript and the target.
                Assert(window.InScope(window.Review) && window.Review.Text == recording.syntheticTranscript &&
                    window.Body.Text == Placeholder, "The review changed before approval.");
                window.TestCommand(Confirm);
                recording.approved = window.Applied && window.Body.Text == recording.syntheticTranscript &&
                    window.Review.TextLength == 0 && window.Body.CanUndo;
                Assert(recording.approved, "The spoken replacement did not verify.");
                yield return new Beat(window, "voice-approved", 1580);
                window.TestCommand(Keys.Control | Keys.Z);
                recording.undoVerified = window.Body.Text == Placeholder && window.Review.Text == recording.syntheticTranscript;
                Assert(recording.undoVerified, "Undo did not restore the original and the reviewed transcript.");
                yield return new Beat(window, "voice-undo", 1600);
            }
            finally
            {
                if (!window.IsDisposed) window.DemoMark(null, false);
                if (sourceWave != null) Array.Clear(sourceWave, 0, sourceWave.Length);
                Array.Clear(pcm, 0, pcm.Length);
                Array.Clear(buffered, 0, buffered.Length);
                if (wave != null) Array.Clear(wave, 0, wave.Length);
            }
        }
    }
}
