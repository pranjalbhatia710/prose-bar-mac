using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text.RegularExpressions;
using System.Windows.Forms;
#if LOCAL_SPEECH
using System.Speech.Recognition;
using System.Speech.Synthesis;
#endif

namespace ProseWindows
{
    [DataContract]
    internal sealed class ProbeTake
    {
        [DataMember] public string reference = "";
        [DataMember] public string transcript = "";
        [DataMember] public string state = "pending";
        [DataMember] public int referenceWords = 0;
        [DataMember] public int wordEdits = 0;
        [DataMember] public bool normalizedExact = false;
        [DataMember] public bool expectedNot = false;
        [DataMember] public bool heardNot = false;
        [DataMember] public long elapsedMs = 0;
        [DataMember] public long waveBytes = 0;
        [DataMember] public bool insertVerified = false;
        [DataMember] public bool undoVerified = false;
    }

    [DataContract]
    internal sealed class SpeechProbe
    {
        [DataMember] public string status = "unavailable";
        [DataMember] public string detail = "The Windows speech assembly was unavailable at build time.";
        [DataMember] public string scope = "Two synthetic English sentences. Local Windows desktop recognizer, open dictation grammar, in-memory WAV only. No microphone, speaker or accent evaluation.";
        [DataMember] public string method = "Elapsed time covers recognizer construction through return to Review, excluding synthesis. Word edits ignore case and punctuation, preserving apostrophes. Digits differ from spelled numbers.";
        [DataMember] public string locale = "";
        [DataMember] public string voice = "";
        [DataMember] public List<ProbeTake> takes = new List<ProbeTake>();

        internal static void Measure(Writer window, string evidence)
        {
            SpeechProbe report = new SpeechProbe();
#if LOCAL_SPEECH
            try { report.Exercise(window); }
            catch (Exception problem)
            {
                report.status = "error";
                report.detail = problem.GetType().Name + " during the synthetic speech probe.";
            }
            finally { window.TestCommand(Keys.Escape); }
#endif
            using (FileStream file = File.Create(Path.Combine(evidence, "speech.json")))
                new DataContractJsonSerializer(typeof(SpeechProbe)).WriteObject(file, report);
            foreach (ProbeTake take in report.takes)
                if (take.state == "recognized" && (!take.insertVerified || !take.undoVerified))
                    throw new InvalidOperationException("Could not verify insertion and Undo of the recognized transcript.");
        }

#if LOCAL_SPEECH
        private void Exercise(Writer window)
        {
            RecognizerInfo recognizer = Writer.SelectRecognizer();
            if (recognizer == null || recognizer.Culture.TwoLetterISOLanguageName != "en")
            {
                detail = "The application did not select an English desktop recognizer.";
                return;
            }
            locale = recognizer.Culture.Name;
            using (SpeechSynthesizer synth = new SpeechSynthesizer())
            {
                foreach (InstalledVoice candidate in synth.GetInstalledVoices(recognizer.Culture))
                {
                    if (!candidate.Enabled) continue;
                    voice = candidate.VoiceInfo.Name;
                    break;
                }
                if (voice.Length == 0)
                {
                    detail = "No enabled voice matched the installed English recognizer.";
                    return;
                }
                synth.SelectVoice(voice);
                foreach (string text in new string[] { Demo.Phrase, "I might not be free Friday after six." })
                {
                    ProbeTake take = new ProbeTake();
                    take.reference = text;
                    using (MemoryStream wave = new MemoryStream())
                    {
                        synth.SetOutputToWaveStream(wave);
                        synth.Speak(text);
                        synth.SetOutputToNull();
                        take.waveBytes = wave.Length;
                        wave.Position = 0;
                        MeasureTake(window, recognizer, wave, take);
                    }
                    takes.Add(take);
                    if (take.state != "recognized" && take.state != "no-words")
                    {
                        status = "incomplete";
                        detail = "The recognizer did not complete a take normally.";
                        return;
                    }
                }
            }
            status = "measured";
            detail = "Read each transcript and word-edit count. Measured does not imply correct.";
        }

        internal static void MeasureTake(Writer window, RecognizerInfo recognizer, MemoryStream wave, ProbeTake take)
        {
            const string original = "Replace this sentence.";
            window.Body.Text = original;
            window.Review.Clear();
            WindowChecks.Focus(window, window.Body, 0, original.Length);
            window.TestCommand(Keys.F2);
            if (!window.HasTarget || !window.InScope(window.Review))
                throw new InvalidOperationException("The synthetic input must enter Review.");
            Stopwatch clock = Stopwatch.StartNew();
            try
            {
                window.RecognizeFixture(recognizer, wave);
                while (window.Listening && clock.ElapsedMilliseconds < 12000)
                {
                    Application.DoEvents();
                    if (window.Listening) System.Threading.Thread.Sleep(8);
                }
                take.elapsedMs = clock.ElapsedMilliseconds;
                take.state = window.Listening ? "timeout" : window.RecognitionState;
                take.transcript = window.Review.Text;
                Score(take);
                if (take.state != "recognized" || window.Body.Text != original) return;
                window.TestCommand(Keys.Control | Keys.Enter);
                take.insertVerified = window.Applied && window.Body.Text == take.transcript;
                if (!take.insertVerified) return;
                window.TestCommand(Keys.Control | Keys.Z);
                take.undoVerified = window.Body.Text == original && window.Review.Text == take.transcript;
            }
            finally { window.TestCommand(Keys.Escape); }
        }

#endif
        private static List<string> Words(string text)
        {
            List<string> tokens = new List<string>();
            foreach (Match match in Regex.Matches(text.Replace('’', '\'').ToLowerInvariant(), @"[\p{L}\p{Nd}]+(?:'[\p{L}\p{Nd}]+)*"))
                tokens.Add(match.Value);
            return tokens;
        }

        internal static void Score(ProbeTake take)
        {
            List<string> a = Words(take.reference), b = Words(take.transcript);
            int[,] edits = new int[a.Count + 1, b.Count + 1];
            for (int i = 0; i <= a.Count; i++) edits[i, 0] = i;
            for (int j = 0; j <= b.Count; j++) edits[0, j] = j;
            for (int i = 1; i <= a.Count; i++)
                for (int j = 1; j <= b.Count; j++)
                    edits[i, j] = Math.Min(1 + Math.Min(edits[i - 1, j], edits[i, j - 1]),
                        edits[i - 1, j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
            take.referenceWords = a.Count;
            take.wordEdits = edits[a.Count, b.Count];
            take.normalizedExact = take.wordEdits == 0;
            take.expectedNot = a.Contains("not");
            take.heardNot = b.Contains("not");
        }
    }
}
