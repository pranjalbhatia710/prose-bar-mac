using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
#if LOCAL_SPEECH
using System.Speech.Recognition;
#endif

namespace ProseWindows
{
    // The manifest stays on the disposable runner. These input types are never exported.
    [DataContract]
    internal sealed class FixtureSet
    {
        [DataMember] public string revision = "";
        [DataMember] public List<Utterance> clips = new List<Utterance>();
    }

    [DataContract]
    internal sealed class Utterance
    {
        [DataMember] public string id = "", pace = "", reference = "", accent = "";
        [DataMember] public int pair = 0, referenceWords = 0;
        [DataMember] public double seconds = 0;
    }

    [DataContract]
    internal sealed class ClipScore
    {
        [DataMember] public string id, pace, accent, state;
        [DataMember] public int pair, referenceWords, wordEdits, swappedEdits;
        [DataMember] public double seconds;
        [DataMember] public long finalMs;
        [DataMember] public bool insertVerified, undoVerified;
        [DataMember(EmitDefaultValue = false)] public DecoderStats decoder = null;
    }

    [DataContract]
    internal sealed class Condition
    {
        [DataMember] public string engine;
        [DataMember] public bool complete = false;
        [DataMember] public List<ClipScore> rows = new List<ClipScore>();
        [DataMember] public int referenceWords, wordEdits, swappedEdits, missingFinals, editFailures;
        [DataMember] public int slowerWords, slowerEdits, fasterWords, fasterEdits;
        [DataMember] public double wordErrorRate, swappedReferenceWordErrorRate;
        [DataMember] public long p50Ms, p95Ms, firstMs, warmP50Ms;
        [DataMember] public int exactClips;

        internal void Summarize()
        {
            referenceWords = rows.Sum(row => row.referenceWords);
            wordEdits = rows.Sum(row => row.wordEdits);
            swappedEdits = rows.Sum(row => row.swappedEdits);
            missingFinals = rows.Count(row => row.state != "recognized");
            editFailures = rows.Count(row => row.state == "recognized" && (!row.insertVerified || !row.undoVerified));
            complete = missingFinals == 0 && editFailures == 0;
            slowerWords = rows.Where(row => row.pace == "slower").Sum(row => row.referenceWords);
            slowerEdits = rows.Where(row => row.pace == "slower").Sum(row => row.wordEdits);
            fasterWords = referenceWords - slowerWords;
            fasterEdits = wordEdits - slowerEdits;
            if (rows.Count != 16 || slowerWords != 72 || fasterWords != 95)
                throw new InvalidDataException("Wrong denominator.");
            wordErrorRate = (double)wordEdits / referenceWords;
            swappedReferenceWordErrorRate = (double)swappedEdits / referenceWords;
            long[] times = rows.Select(row => row.finalMs).OrderBy(t => t).ToArray();
            p50Ms = (times[7] + times[8]) / 2;
            p95Ms = times[15]; // Nearest rank at n=16.
            firstMs = rows[0].finalMs;
            warmP50Ms = rows.Skip(1).Select(row => row.finalMs).OrderBy(t => t).ElementAt(7);
            exactClips = rows.Count(row => row.state == "recognized" && row.wordEdits == 0);
        }
    }

    [DataContract]
    internal sealed class AccentBench
    {
        private const string Revision = "ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5";
        [DataMember] public string revision = Revision;
        [DataMember] public string source = "Sanabria et al., EdAcc test subset, https://doi.org/10.7488/ds/7914. Selected and paired. CC BY-SA 4.0 https://creativecommons.org/licenses/by-sa/4.0/";
        [DataMember] public string timing = "Whole WAV in memory to Review. Includes engine startup on first use. Parakeet stays loaded, Whisper starts a fresh process for each clip. Excludes recording reads, installation, microphone and insertion. p95 nearest rank over all attempts. Warm median excludes the first clip.";
        [DataMember] public string scoring = "Word edit distance, case and punctuation folded, internal apostrophes kept. Missing finals count as all deletions. Swapped control uses the other reference for that speaker.";
        [DataMember] public string status = "starting", failure = "", model = "", modelSha256 = "", runtimeSha256 = "";
        [DataMember] public long setupMs = 0, whisperSetupMs = 0, parakeetSetupMs = 0;
        [DataMember] public string parakeetVersion = "", parakeetModelHash = "";
        [DataMember] public int parakeetBetter = 0, parakeetEqual = 0, parakeetWorse = 0;
        [DataMember] public string parakeetComparator = "";
        [DataMember] public string requiredEngine = "", controlStatus = "not-run";
        [DataMember] public bool requiredPassed = false;
        [DataMember] public int whisperBetter = 0, equal = 0, whisperWorse = 0;
        [DataMember] public List<Condition> engines = new List<Condition>();
        private readonly Stopwatch budget = Stopwatch.StartNew();

        internal static int Run(bool includeWhisper, bool includeParakeet)
        {
            string evidence = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "evidence");
            Directory.CreateDirectory(evidence);
            AccentBench report = new AccentBench();
            try
            {
                using (Workspace workspace = new Workspace())
                {
                    Writer window = workspace.Open(0);
                    window.BeginInvoke((Action)delegate
                    {
                        try { report.Perform(workspace, window, includeWhisper, includeParakeet); }
                        catch (Exception error) { report.failure = error.GetType().Name; }
                        finally { workspace.ExitThread(); }
                    });
                    Application.Run(workspace);
                }
            }
            catch (Exception error) { report.failure = error.GetType().Name; }
            using (FileStream file = File.Create(Path.Combine(evidence, "accents.json")))
                new DataContractJsonSerializer(typeof(AccentBench)).WriteObject(file, report);
            return report.requiredPassed && report.failure.Length == 0 ? 0 : 1;
        }

        private static FixtureSet ReadSet(string path, string temp)
        {
            DirectoryInfo dir = new DirectoryInfo(path);
            if (Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted" ||
                Environment.GetEnvironmentVariable("RUNNER_OS") != "Windows" ||
                Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true" ||
                !Path.IsPathRooted(path) || !Path.IsPathRooted(temp) || !dir.Exists || dir.Parent == null ||
                !String.Equals(dir.Parent.FullName.TrimEnd('\\'), Path.GetFullPath(temp).TrimEnd('\\'), StringComparison.OrdinalIgnoreCase) ||
                (dir.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new InvalidDataException("Use the disposable runner fixture directory.");
            FixtureSet set;
            using (FileStream input = File.OpenRead(Path.Combine(path, "manifest.json")))
            {
                if (input.Length > 32768) throw new InvalidDataException();
                set = (FixtureSet)new DataContractJsonSerializer(typeof(FixtureSet)).ReadObject(input);
            }
            if (set.revision != Revision || set.clips.Count != 16 ||
                set.clips.Select(c => c.id).Distinct().Count() != 16 ||
                set.clips.Sum(c => c.referenceWords) != 167) throw new InvalidDataException();
            for (int index = 0; index < set.clips.Count; index++)
            {
                Utterance clip = set.clips[index];
                int pairNumber = index / 2 + 1;
                string speed = ((pairNumber + index) % 2 == 1) ? "slower" : "faster";
                if (!Regex.IsMatch(clip.id, @"^edacc_\d{2}_\d{5}$") || clip.pair != pairNumber ||
                    clip.pace != speed || clip.seconds < 1.5 || clip.seconds > 5.1 || clip.referenceWords < 6 ||
                    clip.referenceWords > 16 || Regex.Split(clip.reference.Trim(), @"\s+").Length != clip.referenceWords ||
                    clip.accent.Length > 80 || !Regex.IsMatch(clip.reference, @"^[a-zA-Z'\s]+$"))
                    throw new InvalidDataException("Unexpected clip metadata.");
                ReadWave(path, clip);
            }
            return set;
        }

        private static byte[] ReadWave(string path, Utterance clip)
        {
            FileInfo file = new FileInfo(Path.Combine(path, clip.id + ".wav"));
            if (!file.Exists || file.Length > 200000 || file.Length < 44 ||
                (file.Attributes & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException();
            byte[] wav = File.ReadAllBytes(file.FullName);
            if (Encoding.ASCII.GetString(wav, 0, 4) != "RIFF" || Encoding.ASCII.GetString(wav, 8, 4) != "WAVE" ||
                BitConverter.ToUInt16(wav, 20) != 1 || BitConverter.ToUInt16(wav, 22) != 1 ||
                BitConverter.ToInt32(wav, 24) != 16000 || BitConverter.ToUInt16(wav, 34) != 16)
                throw new InvalidDataException("Expected 16 kHz mono PCM.");
            return wav;
        }

        private void Perform(Workspace workspace, Writer window, bool includeWhisper, bool includeParakeet)
        {
            requiredEngine = includeParakeet ? "parakeet" : includeWhisper ? "whisper" : "windows";
            status = "fixture-validation";
            string input = Environment.GetEnvironmentVariable("PROSE_ACCENT_DIR");
            string temp = Environment.GetEnvironmentVariable("RUNNER_TEMP");
            FixtureSet set = ReadSet(input, temp);
            string root = Path.Combine(temp, "prose-runtime-" + Guid.NewGuid().ToString("N"));
            try
            {
                status = "windows-dictation";
                workspace.SetFixtureChoice(SpeechChoice.Windows);
                engines.Add(Measure(window, set, input, null, workspace.ActiveSpeech));
                Condition baseline = engines[0];
                controlStatus = baseline.complete ? "complete" : "failed-control";
                if (includeWhisper)
                {
                    status = "whisper-install";
                    model = LocalModel.Version;
                    modelSha256 = LocalModel.ModelHash;
                    runtimeSha256 = LocalModel.RuntimeHash;
                    Stopwatch setup = Stopwatch.StartNew();
                    using (CancellationTokenSource stop = new CancellationTokenSource(180000))
                        LocalModel.EnsureInstalled(root, delegate(string phase)
                        {
                            status = "setup / " + phase;
                            Application.DoEvents();
                        }, stop.Token);
                    whisperSetupMs = setup.ElapsedMilliseconds;
                    setupMs += whisperSetupMs;
                    status = "whisper-dictation";
                    workspace.SetFixtureChoice(SpeechChoice.Whisper);
                    engines.Add(Measure(window, set, input, root, workspace.ActiveSpeech));
                    LocalModel.Release();
                    for (int i = 0; i < set.clips.Count; i++)
                    {
                        int difference = engines[1].rows[i].wordEdits - engines[0].rows[i].wordEdits;
                        if (difference < 0) whisperBetter++;
                        else if (difference > 0) whisperWorse++;
                        else equal++;
                    }
                }
                if (includeParakeet)
                {
                    status = "parakeet-install";
                    parakeetVersion = Parakeet.Version;
                    parakeetModelHash = Parakeet.ModelHash;
                    Stopwatch setup = Stopwatch.StartNew();
                    using (CancellationTokenSource stop = new CancellationTokenSource(240000))
                        Parakeet.EnsureInstalled(delegate(string phase)
                        {
                            status = "parakeet-setup";
                            Application.DoEvents();
                        }, stop.Token);
                    parakeetSetupMs = setup.ElapsedMilliseconds;
                    // Setup checks that its worker loads. Release it here to measure the
                    // next launch as well as the subsequent warm calls in one report.
                    Parakeet.Release();
                    setupMs += parakeetSetupMs;
                    status = "parakeet-dictation";
                    Condition previous = engines.Last();
                    parakeetComparator = previous.engine;
                    workspace.SetFixtureChoice(SpeechChoice.Parakeet);
                    Condition measured = Measure(window, set, input, null, workspace.ActiveSpeech);
                    engines.Add(measured);
                    for (int i = 0; i < set.clips.Count; i++)
                    {
                        int difference = measured.rows[i].wordEdits - previous.rows[i].wordEdits;
                        if (difference < 0) parakeetBetter++;
                        else if (difference > 0) parakeetWorse++;
                        else parakeetEqual++;
                    }
                }
                if (includeWhisper || includeParakeet)
                {
                    Condition candidate = engines.Last();
                    requiredPassed = candidate.complete && candidate.wordEdits < baseline.wordEdits &&
                        candidate.wordEdits < candidate.swappedEdits;
                }
                else requiredPassed = baseline.complete;
                status = !requiredPassed ? "required-failed" :
                    baseline.complete ? "complete" : "passed-with-failed-control";
            }
            finally
            {
                Parakeet.Release();
                LocalModel.Release();
                if (Directory.Exists(root)) Directory.Delete(root, true);
            }
        }

        private Condition Measure(Writer window, FixtureSet set, string input, string modelFolder, SpeechChoice choice)
        {
            Condition condition = new Condition { engine = choice.ToString().ToLowerInvariant() };
#if LOCAL_SPEECH
            RecognizerInfo recognizer = choice == SpeechChoice.Windows ? Writer.SelectRecognizer() : null;
            if (choice == SpeechChoice.Windows && (recognizer == null || recognizer.Culture.TwoLetterISOLanguageName != "en"))
                throw new InvalidOperationException("No English recognizer.");
#else
            if (choice == SpeechChoice.Windows) throw new PlatformNotSupportedException("No local Windows recognizer.");
#endif
            for (int i = 0; i < set.clips.Count; i++)
            {
                if (budget.ElapsedMilliseconds > 610000) throw new TimeoutException();
                Utterance clip = set.clips[i];
                byte[] wave = ReadWave(input, clip);
                ProbeTake take = new ProbeTake { reference = clip.reference };
                DecoderStats stats = choice == SpeechChoice.Whisper ? new DecoderStats() : null;
                Stopwatch elapsed = Stopwatch.StartNew();
                try
                {
                    if (choice != SpeechChoice.Windows) MeasureLocal(window, modelFolder, wave, take, stats);
#if LOCAL_SPEECH
                    else using (MemoryStream stream = new MemoryStream(wave, false))
                        SpeechProbe.MeasureTake(window, recognizer, stream, take);
#endif
                }
                catch (Exception error)
                {
                    take.state = error.GetType().Name;
                    take.transcript = "";
                    take.elapsedMs = elapsed.ElapsedMilliseconds;
                }
                if (take.state != "recognized") take.transcript = "";
                SpeechProbe.Score(take);
                ProbeTake swapped = new ProbeTake { reference = set.clips[i ^ 1].reference, transcript = take.transcript };
                SpeechProbe.Score(swapped);
                condition.rows.Add(new ClipScore {
                    id = clip.id, pair = clip.pair, accent = clip.accent, pace = clip.pace, seconds = clip.seconds,
                    state = take.state, referenceWords = clip.referenceWords, wordEdits = take.wordEdits,
                    swappedEdits = swapped.wordEdits, finalMs = take.elapsedMs, decoder = stats,
                    insertVerified = take.insertVerified, undoVerified = take.undoVerified
                });
                if (take.referenceWords != clip.referenceWords) throw new InvalidDataException();
            }
            condition.Summarize();
            return condition;
        }

        private static void MeasureLocal(Writer window, string modelFolder, byte[] wave, ProbeTake take, DecoderStats stats)
        {
            const string original = "Replace this sentence.";
            window.Body.Text = original;
            window.Review.Clear();
            WindowChecks.Focus(window, window.Body, 0, original.Length);
            window.TestCommand(Keys.F2);
            if (!window.HasTarget || !window.InScope(window.Review)) throw new InvalidOperationException();
            Stopwatch clock = Stopwatch.StartNew();
            using (CancellationTokenSource stop = new CancellationTokenSource(45000))
            {
                Task<string> job = Task.Run(() => window.DecodeRecording(wave, stop.Token, modelFolder, stats));
                while (!job.IsCompleted)
                {
                    Application.DoEvents();
                    if (!job.IsCompleted) Thread.Sleep(8);
                }
                window.AppendRecognized(job.GetAwaiter().GetResult());
            }
            take.elapsedMs = clock.ElapsedMilliseconds;
            take.transcript = window.Review.Text;
            take.state = String.IsNullOrWhiteSpace(take.transcript) ? "no-words" : "recognized";
            if (take.state != "recognized" || window.Body.Text != original) return;
            window.TestCommand(Keys.Control | Keys.Enter);
            take.insertVerified = window.Applied && window.Body.Text == take.transcript;
            if (!take.insertVerified) return;
            window.TestCommand(Keys.Control | Keys.Z);
            take.undoVerified = window.Body.Text == original && window.Review.Text == take.transcript;
        }
    }
}
