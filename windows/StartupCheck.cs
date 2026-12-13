using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Threading;
using System.Windows.Forms;

namespace ProseWindows
{
    internal sealed partial class Workspace
    {
        internal CancellationToken? StartupToken
        {
            get { return preparation == null ? (CancellationToken?)null : preparation.Token; }
        }
    }

    internal sealed partial class Writer
    {
        internal WaveCapture.Take FixtureTake { get { return capture as WaveCapture.Take; } }
        internal bool FixtureBusy { get { return Busy; } }
        internal bool HasHeldTake { get { return heldSpeech != null; } }
    }

    [DataContract]
    internal sealed class StartupTake
    {
        [DataMember] public string mode;
        [DataMember] public long firstF8Ms, pcmMs, secondF8ToReviewMs;
        [DataMember] public long verificationMs, workerMs;
        [DataMember] public bool exact, queuedDuringTake, inserted, restored;
    }

    // Only the device boundary is replaced. The two commands, asynchronous
    // decoder, Review, target binding and Undo are the normal Writer paths.
    [DataContract]
    internal sealed class StartupCheck
    {
        internal static bool Enabled { get; private set; }
        internal static bool Serial { get; private set; }
        internal static string Copied;
        internal static long VerificationMs, WorkerMs;
        [DataMember] public string input = "LibriSpeech-1272-135031-0018.wav";
        [DataMember] public string scope = "Paced public PCM. New worker, same host filesystem cache. No microphone. Start times exclude device open.";
        [DataMember] public List<StartupTake> takes = new List<StartupTake>();
        [DataMember] public List<string> conflictsPrevented = new List<string>();
        [DataMember] public bool settingsPreservedLoad = false, canceled = false, passed = false;
        [DataMember] public string failure = "";
        [DataMember] public List<long> originalHashMs = new List<long>();
        [DataMember] public List<long> selectedHashMs = new List<long>();

        internal static int Run()
        {
            if (!Program.IsFixture || Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted" ||
                Environment.GetEnvironmentVariable("RUNNER_OS") != "Windows" || !Parakeet.IsInstalled) return 2;

            StartupCheck report = new StartupCheck();
            Enabled = true;
            try
            {
                using (Workspace owner = new Workspace())
                {
                    Writer window = owner.Open(1);
                    owner.SetFixtureChoice(SpeechChoice.Parakeet);
                    window.BeginInvoke((Action)delegate
                    {
                        try { report.Check(owner,window); }
                        catch (Exception error) { report.failure = error.GetType().Name + " " + error.Message; }
                        finally
                        {
                            owner.CancelPreparation();
                            owner.ExitThread();
                        }
                    });
                    Application.Run(owner);
                }
            }
            finally
            {
                Serial = Enabled = false;
                Parakeet.Release();
            }
            string path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "evidence");
            Directory.CreateDirectory(path);
            using (var file = File.Create(Path.Combine(path, "startup.json")))
                new DataContractJsonSerializer(typeof(StartupCheck)).WriteObject(file,report);
            return report.passed ? 0 : 1;
        }

        private static void Require(bool condition, string failure)
        {
            if (!condition) throw new InvalidOperationException(failure);
        }

        private static void Until(Func<bool> done, int limit)
        {
            var clock = Stopwatch.StartNew();
            while (!done())
            {
                if (clock.ElapsedMilliseconds > limit) throw new TimeoutException("Native review timed out.");
                Application.DoEvents();
                if (!done()) Thread.Sleep(2);
            }
        }

        private void Check(Workspace owner, Writer window)
        {
            byte[] pcm = Demo.ReadingPcm();
            CompareHashes();
            // Reproduce F4 while the selected model is still loading. Esc
            // must cancel on request even after leaving the options window.
            owner.PrepareSelectedSpeech(window);
            CancellationToken? pending = owner.StartupToken;
            Require(pending.HasValue, "Expected startup before F4.");
            window.TestCommand(Keys.F4);
            settingsPreservedLoad = !pending.Value.IsCancellationRequested && !owner.SettingsVisible;
            Require(settingsPreservedLoad, "Viewing settings discarded the initial load.");
            if (!owner.StartupToken.HasValue) { Parakeet.Release(); owner.PrepareSelectedSpeech(window); }
            CancellationToken? current = owner.StartupToken;
            window.TestCommand(Keys.Escape);
            canceled = current.HasValue && current.Value.IsCancellationRequested && !owner.StartupToken.HasValue;
            Require(canceled, "Escape did not cancel startup.");
            Parakeet.Release();
            Application.DoEvents();

            // The worker is real. Queue its continuation behind the edits on
            // the UI thread, including a value-preserving edit and a rebind.
            foreach (string mode in new string[] { "draft", "edit-back", "subject", "caret-back" })
                Delayed(window,pcm,mode);

            // Alternate the order of fresh workers. The control defers the
            // entire load until stop. Only the warm condition keeps a worker.
            foreach (string mode in new string[] { "serial", "overlap", "warm", "overlap", "serial",
                                                    "warm", "serial", "overlap", "warm" })
            {
                Serial = mode == "serial";
                if (mode != "warm") Parakeet.Release();
                Exercise(owner,window,pcm,mode);
            }
            passed = true;
        }

        private void Delayed(Writer window, byte[] pcm, string mode)
        {
            const string body = "Keep this line.", subject = "Tuesday at noon", draft = "Earlier draft.";
            window.Body.Text = body;
            window.Heading.Text = subject;
            window.Review.Text = draft;
            WindowChecks.Focus(window,window.Body,0,body.Length);
            window.TestCommand(Keys.F8);
            WaveCapture.Take device = window.FixtureTake;
            Require(device != null && window.HasTarget, "Delayed take did not open.");
            for (int offset = 0; offset < pcm.Length; offset += WaveCapture.Block)
            {
                int count = Math.Min(WaveCapture.Block,pcm.Length-offset);
                device.Append(pcm,offset,count,offset+count == pcm.Length);
            }
            window.TestCommand(Keys.F8);
            Require(window.FixtureBusy, "Expected ongoing transcription.");
            if (mode == "draft" || mode == "edit-back")
            {
                window.Review.Text = "Current draft.";
                if (mode == "edit-back") window.Review.Text = draft;
            }
            else if (mode == "subject")
            {
                window.Heading.Focus();
                window.TestCommand(Keys.F2);
                Require(window.HasTarget && window.InScope(window.Review), "Expected a new Subject binding.");
            }
            else
            {
                window.Body.Select(1,0);
                window.Body.Select(0,body.Length);
            }
            Thread.Sleep(350);
            Until(() => !window.FixtureBusy,64000);
            string expected = mode == "draft" ? "Current draft." : draft;
            Require(window.Review.Text == expected && window.Body.Text == body && window.Heading.Text == subject,
                    mode + " - late transcript changed the draft or destination.");
            Require(window.HasHeldTake && Copied == null, mode + " - no separate, unshared take.");
            window.TestCommand(Keys.F9,queued:true);
            window.TestCommand(Keys.F9,repeat:true);
            Require(window.HasHeldTake && Copied == null, "Queued F9 copied an unseen take.");
            window.TestCommand(Keys.Control | Keys.Enter);
            Require(!window.Applied && window.Review.Text == expected &&
                window.Body.Text == body && window.Heading.Text == subject, "Confirmed with unresolved speech.");
            if (mode != "edit-back")
            {
                window.TestCommand(Keys.F9);
                Require(!window.HasHeldTake && !String.IsNullOrEmpty(Copied), "Copy failed.");
                ProbeTake proof = new ProbeTake { reference = Demo.Reference, transcript = Copied };
                SpeechProbe.Score(proof);
                Require(proof.normalizedExact && window.Review.Text == expected, "Copied a mixed or incomplete take.");
                Copied = null;
            }
            window.TestCommand(Keys.Escape);
            Require(!window.HasHeldTake && Copied == null && window.Review.Text == expected,
                    "Discard left a take behind or changed Review.");
            conflictsPrevented.Add(mode);
        }

        private void CompareHashes()
        {
            // Same verified fixture file. Alternate order and check the full
            // digest on every pass, including the final incomplete block.
            string source = Path.Combine(Environment.GetEnvironmentVariable("RUNNER_TEMP"),
                                         "prose-parakeet-v3-int8","encoder.int8.onnx");
            foreach (bool original in new bool[]{ true,false,false,true,true,false })
            {
                using (FileStream input = File.OpenRead(source))
                {
                    Stopwatch clock = Stopwatch.StartNew();
                    if (original)
                    {
                        using (SHA256 sha = SHA256.Create())
                            Require(BitConverter.ToString(sha.ComputeHash(input)).Replace("-","")
                                    .Equals(Parakeet.ModelHash,StringComparison.OrdinalIgnoreCase), "Reference hash mismatch.");
                        originalHashMs.Add(clock.ElapsedMilliseconds);
                    }
                    else
                    {
                        Require(LocalModel.Matches(input,Parakeet.ModelHash), "Verification mismatch.");
                        selectedHashMs.Add(clock.ElapsedMilliseconds);
                    }
                }
            }
        }

        private void Exercise(Workspace owner, Writer window, byte[] pcm, string mode)
        {
            const string original = "Tuesday at noon.";
            VerificationMs = WorkerMs = 0;
            var take = new StartupTake { mode = mode };
            takes.Add(take);
            window.Body.Text = original;
            window.Review.Clear();
            WindowChecks.Focus(window,window.Body,0,original.Length);
            var clock = Stopwatch.StartNew();
            window.TestCommand(Keys.F8);
            take.firstF8Ms = clock.ElapsedMilliseconds;
            WaveCapture.Take device = window.FixtureTake;
            Require(device != null && window.HasTarget && window.InScope(window.Review), "F8 did not pin the selection.");
            take.queuedDuringTake = owner.StartupToken.HasValue;
            Require(mode == "warm" || take.queuedDuringTake != Serial, "Load queued on the wrong command.");
            clock.Restart();
            for (int offset = 0; offset < pcm.Length; offset += WaveCapture.Block)
            {
                int count = Math.Min(WaveCapture.Block,pcm.Length-offset);
                int deadline = (offset+count+31)/32;
                Until(() => clock.ElapsedMilliseconds >= deadline,5000);
                device.Append(pcm,offset,count,offset+count == pcm.Length);
            }
            take.pcmMs = clock.ElapsedMilliseconds;
            Require(window.Review.TextLength == 0 && window.Body.Text == original, "Wrote before Stop.");
            clock.Restart();
            window.TestCommand(Keys.F8);
            Until(() => !window.FixtureBusy,64000);
            take.secondF8ToReviewMs = clock.ElapsedMilliseconds;
            take.verificationMs = VerificationMs;
            take.workerMs = WorkerMs;
            string words = window.Review.Text;
            ProbeTake proof = new ProbeTake { reference = Demo.Reference, transcript = words };
            SpeechProbe.Score(proof);
            take.exact = proof.normalizedExact && window.Body.Text == original;
            Require(take.exact, "Unexpected spoken words or premature insert.");
            window.TestCommand(Keys.Control | Keys.Enter,queued:true);
            window.TestCommand(Keys.Control | Keys.Enter,repeat:true);
            Require(!window.Applied && window.Body.Text == original && window.Review.Text == words,
                    "Old or held shortcut approved speech.");
            window.TestCommand(Keys.Control | Keys.Enter);
            take.inserted = window.Applied && window.Body.Text == words;
            Require(take.inserted,"Review did not insert the complete take.");
            window.TestCommand(Keys.Control | Keys.Z);
            take.restored = window.Body.Text == original && window.Review.Text == words;
            Require(take.restored, "Undo failed to restore original.");
            Until(() => !owner.StartupToken.HasValue,3000);
        }
    }
}
