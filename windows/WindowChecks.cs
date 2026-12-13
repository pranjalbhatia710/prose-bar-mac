using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Windows.Forms;

namespace ProseWindows
{
    [DataContract]
    internal sealed class Report
    {
        [DataMember] public bool passed = false;
        [DataMember] public string failure = "";
        [DataMember] public int windows = 0;
        [DataMember] public bool interactive = Environment.UserInteractive;
        [DataMember] public bool foregroundAtStart = false;
        [DataMember] public bool styleChecked = false;
        [DataMember] public string speech = "Not examined";
        [DataMember] public string scope = "App-owned WinForms windows, native EDIT, command dispatch, synthetic text. No system keys, clipboard or microphone. Separate in-memory speech probe in speech.json.";
        [DataMember] public List<string> checks = new List<string>();
        [DataMember] public List<string> images = new List<string>();
    }

    internal static class WindowChecks
    {
        private static readonly string Evidence = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "evidence");
        private static readonly Report Result = new Report();
        private const Keys Confirm = Keys.Control | Keys.Enter;
        private const Keys Undo = Keys.Control | Keys.Z;

        internal static int Run()
        {
            Directory.CreateDirectory(Evidence);
            try
            {
                using (Workspace workspace = new Workspace())
                {
                    Writer message = workspace.Open(0);
                    message.BeginInvoke((Action)delegate
                    {
                        try
                        {
                            Exercise(workspace, message);
                            SpeechProbe.Measure(message, Evidence);
                            SetupChecks(workspace, message);
                        }
                        catch (Exception error) { RecordError(error); }
                        finally { workspace.ExitThread(); }
                    });
                    Application.Run(workspace);
                }
            }
            catch (Exception error) { RecordError(error); }
            using (FileStream file = File.Create(Path.Combine(Evidence, "results.json")))
            {
                new DataContractJsonSerializer(typeof(Report)).WriteObject(file, Result);
            }
            return Result.passed ? 0 : 1;
        }

        private static void RecordError(Exception error)
        {
            Result.passed = false;
            Result.failure = error.GetType().Name + " " + error.Message;
        }

        private static void Require(bool condition, string name)
        {
            if (!condition) throw new InvalidOperationException(name);
        }

        private static void Check(bool condition, string name)
        {
            Require(condition, name);
            Result.checks.Add(name);
        }

        internal static void Focus(Writer window, TargetBox field, int start, int count)
        {
            window.Activate();
            Application.DoEvents();
            field.Focus();
            field.Select(start, count);
            Application.DoEvents();
            Require(window.InScope(field), "Expected the active native field. Interactive=" +
                Environment.UserInteractive + ", threadActive=" + (Native.GetActiveWindow() == window.Handle) +
                ", focused=" + (Native.GetFocus() == field.Handle) +
                ", foreground=" + (Native.GetForegroundWindow() == window.Handle));
            Require(field.SelectionStart == start && field.SelectionLength == count, "Fixture range mismatch");
        }

        private static void Arm(Writer window, TargetBox field, int start, int count, string draft)
        {
            Focus(window, field, start, count);
            window.TestCommand(Keys.F2);
            Require(window.HasTarget && window.InScope(window.Review), "F2 must bind the focused target and focus Review");
            window.Review.Text = draft;
            window.Review.Select(draft.Length, 0);
        }

        private static void Refused(Writer window, string expectedBody, string expectedDraft, string why)
        {
            window.TestCommand(Confirm);
            Check(!window.Applied && window.Body.Text == expectedBody && window.Review.Text == expectedDraft, why);
        }

        // Ask the visible client controls to paint themselves. Never read the desktop
        // or another process. Fail on an empty control render instead of fabricating text.
        internal static Bitmap CaptureClient(Writer window)
        {
            window.Refresh();
            Application.DoEvents();
            Panel view = window.Surface;
            Bitmap bitmap = new Bitmap(view.Width, view.Height, PixelFormat.Format32bppRgb);
            try
            {
                view.DrawToBitmap(bitmap, view.ClientRectangle);
                return bitmap;
            }
            catch
            {
                bitmap.Dispose();
                throw;
            }
        }

        private static void Capture(Writer window, string file)
        {
            using (Bitmap bitmap = CaptureClient(window))
            {
                Rectangle area = window.Body.Parent.Bounds;
                int ink = 0;
                for (int y = area.Top + 5; y < area.Bottom - 5; y++)
                    for (int x = area.Left + 6; x < area.Right - 30; x++)
                    {
                        Color pixel = bitmap.GetPixel(x, y);
                        if (pixel.R < 135 && pixel.G < 150 && pixel.B < 150) ink++;
                    }
                Require(ink > 45 && ink < area.Width * area.Height / 2,
                    "Expected real body text in the window capture " + file + ", ink pixels " + ink);
                bitmap.Save(Path.Combine(Evidence, file), ImageFormat.Png);
            }
            Result.images.Add(file);
        }

        private sealed class InterruptedFile : MemoryStream
        {
            private readonly System.Threading.CancellationTokenSource stop;
            internal InterruptedFile(System.Threading.CancellationTokenSource stop) : base(new byte[512*1024+1])
            { this.stop = stop; }
            public override int Read(byte[] buffer,int offset,int count)
            {
                int n = base.Read(buffer,offset,count);
                stop.Cancel();
                return n;
            }
        }

        private static void SetupChecks(Workspace workspace, Writer message)
        {
            const string digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
            using (MemoryStream valid = new MemoryStream(new byte[] { 97, 98, 99 }))
            using (MemoryStream changed = new MemoryStream(new byte[] { 97, 98, 100 }))
                Check(LocalModel.Matches(valid, digest) && !LocalModel.Matches(changed, digest),
                    "Setup | SHA-256 accepts a known fixture and rejects a one-byte change");
            using (var stop = new System.Threading.CancellationTokenSource())
            using (var interrupted = new InterruptedFile(stop))
            {
                bool canceled = false;
                try { LocalModel.Matches(interrupted, digest, stop.Token); }
                catch (OperationCanceledException) { canceled = true; }
                Check(canceled && interrupted.Position > 0 && interrupted.Position < interrupted.Length,
                    "Setup | Cancel verification before the full file is read");
            }
            Check(LocalModel.Allowed(new Uri("https://release-assets.githubusercontent.com/")) &&
                LocalModel.Allowed(new Uri("https://cdn-lfs.hf.co/")) &&
                !LocalModel.Allowed(new Uri("http://github.com/")) &&
                !LocalModel.Allowed(new Uri("https://github.com.example.org/")),
                "Setup | Reject insecure and unrelated redirect hosts");
            byte[] samples = new byte[8000];
            bool silent = false, shortTake = false;
            try { WaveCapture.Pack(samples, samples.Length); }
            catch (InvalidDataException) { silent = true; }
            samples[1] = 8;
            try { WaveCapture.Pack(samples, 100); }
            catch (InvalidDataException) { shortTake = true; }
            Check(silent && shortTake, "Capture | Reject silent and short buffers without opening an audio device");
            bool click = false, constant = false;
            try { WaveCapture.Pack(samples, samples.Length); }
            catch (InvalidDataException) { click = true; }
            for (int i = 1; i < samples.Length; i += 2) samples[i] = 8;
            try { WaveCapture.Pack(samples, samples.Length); }
            catch (InvalidDataException) { constant = true; }
            Check(click && constant, "Capture | A click or steady DC offset cannot trigger recognition");
            for (int i = 3; i < samples.Length; i += 4) samples[i] = 0;
            using (var take = new WaveCapture.Take())
            {
                const int block = WaveCapture.Block;
                byte[] chunks = new byte[4 * block + 346];
                for (int i = block; i < chunks.Length; i += 2)
                {
                    chunks[i] = (byte)(i % 227);
                    chunks[i+1] = (byte)((i / block) * 5);
                }
                bool truncated = false, odd = false;
                try { take.Append(chunks,0,block-2,false); }
                catch (InvalidDataException) { truncated = true; }
                try { take.Append(chunks,0,19,true); }
                catch (InvalidDataException) { odd = true; }
                Check(odd && truncated, "Capture | Reject partial interior and split-sample frames");
                take.Append(chunks,0,block,false);
                double quiet = take.Level;
                for (int i = 1; i < 4; i++) take.Append(chunks,i*block,block,false);
                Check(quiet == 0 && take.Level > 0.1, "Capture | Real block levels drive motion, silence gives zero");
                take.Append(chunks,4*block,346,true);
                byte[] assembled = take.Finish();
                bool equal = assembled.Length == chunks.Length + 44;
                for (int i = 0; equal && i < chunks.Length; i++) equal = assembled[i+44] == chunks[i];
                Check(equal, "Capture | Last short device block and all earlier samples survive byte-for-byte");
            }
            byte[] wave = WaveCapture.Pack(samples, samples.Length);
            Check(wave.Length == samples.Length + 44 && BitConverter.ToInt32(wave, 24) == 16000 &&
                BitConverter.ToInt16(wave, 22) == 1 && BitConverter.ToInt16(wave, 34) == 16 &&
                BitConverter.ToInt32(wave, 40) == samples.Length && wave[45] == 8,
                "Capture | PCM bytes form a 16 kHz mono WAV entirely in memory");
            bool refused = false;
            try { workspace.SetChoice(SpeechChoice.Parakeet); }
            catch (InvalidOperationException) { refused = true; }
            Check(refused && workspace.ActiveSpeech == SpeechChoice.Windows,
                "Setup | Scripted mode cannot persist an engine choice");
            using (SpeechOptions setup = new SpeechOptions(workspace,true))
            {
                setup.Show(message);
                Application.DoEvents();
                Panel view = setup.Surface;
                Check(setup.Text == "Welcome to Prose" && !workspace.QuickEnabled &&
                    workspace.ActiveSpeech == SpeechChoice.Windows && !message.Listening,
                    "Welcome | No keyboard registration, speech selection or live capture without opt-in");
                using (Bitmap image = new Bitmap(view.Width, view.Height, PixelFormat.Format32bppRgb))
                {
                    view.DrawToBitmap(image, view.ClientRectangle);
                    image.Save(Path.Combine(Evidence, "08-speech-setup.png"), ImageFormat.Png);
                }
                Result.images.Add("08-speech-setup.png");
                setup.Close();
            }
            Check(workspace.ActiveSpeech == SpeechChoice.Windows,
                "Setup | Opening and closing the chooser leaves speech selection unchanged");
            workspace.SetFixtureChoice(SpeechChoice.Whisper);
            Check(workspace.ActiveSpeech == SpeechChoice.Whisper, "Setup | Fixture selects Whisper in memory");
            workspace.SetFixtureChoice(SpeechChoice.Parakeet);
            Check(workspace.ActiveSpeech == SpeechChoice.Parakeet, "Setup | Fixture selects Parakeet in memory");
            workspace.PrepareSelectedSpeech(message);
            Check(!workspace.CancelPreparation(), "Setup | Fixture mode never preloads on launch");
            Check(Demo.MatchesSpokenPhrase("I might be free Friday after 6.") &&
                !Demo.MatchesSpokenPhrase("I will be free Friday after 6.") &&
                !Demo.MatchesSpokenPhrase("I might be free Thursday after 6.") &&
                !Demo.MatchesSpokenPhrase("I might be free Friday after 7.") &&
                !Demo.MatchesSpokenPhrase("I might not be free Friday after six."),
                "Speech | Require the hedge, negation, day and time to agree before demo approval");
            workspace.SetFixtureChoice(SpeechChoice.Windows);
        }

        [DllImport("user32.dll", EntryPoint = "SendMessageW", ExactSpelling = true)]
        private static extern IntPtr SendCharacter(IntPtr field, int message, IntPtr character, IntPtr repeats);

        private const string Plain = "i will send the revised drawings by noon on Tuesday";
        private const string Chat = "i'll send the revised drawings by noon on Tuesday";
        private const string Email = "I will send the revised drawings by noon on Tuesday.";

        private static void ExerciseStyle(Writer window, string channel, string expected)
        {
            const string before = "Hi Jo,\r\n[reply]\r\nThanks";
            int start = before.IndexOf("[reply]", StringComparison.Ordinal);
            window.Body.Text = before;
            Arm(window, window.Body, start, 7, "");
            for (int n = 0; n < Plain.Length; n++)
            {
                Require(window.InScope(window.Review), "Review must own typing focus");
                // Only the synthetic app-owned EDIT receives this WM_CHAR.
                SendCharacter(window.Review.Handle, 0x0102, new IntPtr((int)Plain[n]), new IntPtr(1));
                Require(window.Review.Text == Plain.Substring(0, n + 1) && !window.StyleActive,
                    "Typing must preserve each entered character");
            }
            Check(window.Body.Text == before && window.HasTarget && window.Review.Text == Plain,
                channel + " | Ordinary typing preserves the exact draft and destination");
            window.Review.Select(2, 4);
            window.TestCommand(Keys.F6);
            Check(window.StyleActive && window.Review.Text == expected && window.Body.Text == before &&
                window.HasTarget && window.Body.SelectedText == "[reply]" && !window.Applied,
                channel + " | F6 changes only Review and keeps the bound selection");
            window.TestCommand(Confirm,queued:true);
            window.TestCommand(Confirm,repeat:true);
            Check(!window.Applied && window.Body.Text == before && window.Review.Text == expected && window.HasTarget,
                channel + " | Queued and held confirmations cannot approve an unseen style");
            window.TestCommand(Keys.F6);
            Check(!window.StyleActive && window.Review.Text == Plain &&
                window.Review.SelectionStart == 2 && window.Review.SelectionLength == 4 && window.HasTarget,
                channel + " | F6 restores exact source and Review selection");
            window.TestCommand(Keys.F6);
            window.TestCommand(Confirm);
            Check(window.Applied && window.Body.Text == before.Replace("[reply]", expected) &&
                window.Review.TextLength == 0 && !window.StyleActive && !window.HasTarget,
                channel + " | Only confirmation replaces the intended words");
            window.TestCommand(Undo);
            Check(window.Body.Text == before && window.Review.Text == Plain && !window.StyleActive,
                channel + " | Native Undo restores the body and original unstyled draft");

            Arm(window, window.Body, start, 7, Plain);
            window.TestCommand(Keys.F6);
            window.Body.Select(start + 1, 7);
            window.TestCommand(Keys.F6);
            window.TestCommand(Keys.F6);
            Refused(window, before, expected, channel + " | F6 cannot revive a moved target");

            const string replacement = "I might not send the drawings to Renée until Thursday.";
            Arm(window, window.Body, start, 7, Plain);
            window.TestCommand(Keys.F6);
            window.Review.Text = replacement;
            window.TestCommand(Keys.F6);
            Check(!window.StyleActive && window.Review.Text == replacement && window.Body.Text == before,
                channel + " | Manual edits discard the old preview and preserve a hedge and negation");
            window.Review.Text = expected;
            window.TestCommand(Keys.F6);
            Check(!window.StyleActive && window.Review.Text == expected,
                channel + " | Recreating the prior preview cannot restore a stale snapshot");

            Arm(window, window.Body, start, 7, Plain);
            window.TestCommand(Keys.F6);
            EventHandler edit = delegate { window.Review.Text = replacement; };
            window.Body.GotFocus += edit;
            try { Refused(window, before, replacement, channel + " | Reject a draft change during final focus"); }
            finally { window.Body.GotFocus -= edit; }
        }

        private static void StyleChecks(Writer message, Writer mail, Writer note)
        {
            ExerciseStyle(message, "Message", Chat);
            ExerciseStyle(mail, "Email", Email);
            const string protectedWords = "send it to Renée by 6:30 on Tuesday only if Jo agrees";
            string prefaced = "Just wanted to let you know that I will " + protectedWords;
            Arm(message, message.Body, 0, 0, prefaced);
            message.TestCommand(Keys.F6);
            Check(message.Review.Text == "I'll " + protectedWords && message.StyleActive,
                  "Style | Remove one lead-in while preserving accents, time and a condition");
            message.TestCommand(Keys.F6);
            Check(message.Review.Text == prefaced && !message.StyleActive,
                  "Style | Restore an entire prefaced draft");
            Arm(message, message.Body, 0, 0, "i will " + protectedWords);
            message.TestCommand(Keys.F6);
            Check(message.Review.Text == "i'll " + protectedWords, "Style | Preserve names, time and conditions");
            message.Review.AppendText(" and not before");
            message.TestCommand(Keys.F6);
            Check(!message.StyleActive && message.Review.Text == "i'll " + protectedWords + " and not before",
                "Style | Appending an edit invalidates restore");
            bool unchanged = true;
            foreach (string close in new string[] {
                "i will not send this", "i Will send this", "i willowy tree", "i won't send this",
                "i will send this\r\non Tuesday", "“i will send this”", "I might send this",
                "I just wanted to let you know that I might send this",
                "I wanted to let you know that if that works I will send it",
                "Just wanted to let you know that I will not send it",
                "I will my house to Jo", "I will my shares to the foundation",
                "You said I wanted to let you know that I will send it",
                "I wanted to let you know that “I will” is the title"
            })
            {
                message.Review.Text = close;
                message.TestCommand(Keys.F6);
                unchanged &= message.Review.Text == close && !message.StyleActive;
            }
            Check(unchanged, "Style | Preserve direct negatives, names, near-matches, quotes and line breaks");
            Arm(mail, mail.Body, 0, 0, "i will not send this until Tuesday?");
            mail.TestCommand(Keys.F6);
            Check(mail.Review.Text == "I will not send this until Tuesday?",
                "Style | Preserve the negative and question mark in an email");
            mail.Review.Text = "i will send the drawing as Draft-v2.pdf";
            mail.TestCommand(Keys.F6);
            Check(mail.Review.Text == "I will send the drawing as Draft-v2.pdf",
                "Style | No extra punctuation on a filename");
            mail.Review.Text = Plain;
            mail.Review.ReadOnly = true;
            try
            {
                mail.TestCommand(Keys.F6);
                Check(!mail.StyleActive && mail.Review.Text == Plain, "Style | Never rewrite a read-only draft");
            }
            finally { mail.Review.ReadOnly = false; }
            Arm(note, note.Body, 0, 0, Plain);
            note.TestCommand(Keys.F6);
            Check(!note.StyleActive && note.Review.Text == Plain, "Style | Notes stay untouched");
            Result.styleChecked = true;
        }

        private static void Exercise(Workspace workspace, Writer message)
        {
            Result.speech = Writer.SpeechCapability();
            Result.windows = 1;
            message.Heading.Text = "Friday plans";
            const string original = "I might be free Friday after six.";
            const string reply = "I can’t promise yet.";
            message.Body.Text = original;
            Arm(message, message.Body, original.Length, 0, " " + reply);
            Result.foregroundAtStart = Native.GetForegroundWindow() == message.Handle;
            Check(message.Body.Text == original && message.Body.IsHandleCreated &&
                message.Review.IsHandleCreated && message.Body.Handle != message.Review.Handle,
                "Message | Review stays separate from the native destination");
            Capture(message, "01-message-review.png");
            message.TestCommand(Confirm);
            Check(message.Applied && message.Body.Text == original + " " + reply &&
                message.Body.CanUndo && message.Review.Text == "" && message.Body.Focused,
                "Message | Insert at caret, preserve hedge, create native undo");
            Capture(message, "02-message-inserted.png");
            message.TestCommand(Confirm);
            Check(!message.Applied && message.Body.Text == original + " " + reply,
                "Message | Repeating confirmation cannot duplicate a write");
            message.TestCommand(Undo);
            Check(message.Body.Text == original && message.Review.Text == " " + reply,
                "Message | Ctrl+Z restores the exact body and retains the draft");
            Capture(message, "03-message-undo.png");

            message.TestCommand(Keys.Control | Keys.D2);
            Writer mail = workspace.Open(1);
            Result.windows++;
            const string email = "Hello Jo,\r\n\r\nI can send the draft on Thursday.\r\n\r\nThanks,\r\nSam";
            const string replacement = "might send the draft on Friday";
            const string selected = "can send the draft on Thursday";
            int at = email.IndexOf(selected, StringComparison.Ordinal);
            mail.Heading.Text = "Draft timeline";
            mail.Body.Text = email;
            Arm(mail, mail.Body, at, selected.Length, replacement);
            Check(mail.Handle != message.Handle && mail.Body.SelectedText == selected,
                "Email | Separate window, exact multiline selection");
            Capture(mail, "04-email-review.png");
            mail.TestCommand(Confirm);
            Check(mail.Applied && mail.Body.Text == email.Replace(selected, replacement) &&
                message.Body.Text == original && mail.Heading.Text == "Draft timeline",
                "Email | Replace only selected words, preserve CRLF and other window");
            Capture(mail, "05-email-replaced.png");
            mail.TestCommand(Undo);
            Check(mail.Body.Text == email, "Email | Native undo restores the selected words");
            Arm(mail, mail.Heading, 0, 5, "Review");
            mail.TestCommand(Confirm);
            Check(mail.Applied && mail.Heading.Text == "Review timeline" && mail.Body.Text == email,
                "Email | Single-line subject is an independent edit target");
            mail.TestCommand(Undo);
            Check(mail.Heading.Text == "Draft timeline", "Email | Subject undo is local to the subject");

            mail.TestCommand(Keys.Control | Keys.D3);
            Writer note = workspace.Open(2);
            Result.windows++;
            const string notes = "Café  /  pickup\r\nAsk Renée about the blue folder.";
            const string item = "Vérifier l’heure — 6:30";
            note.Heading.Text = "Friday errands";
            note.Body.Text = notes;
            Arm(note, note.Body, notes.Length, 0, "\r\n" + item);
            Check(note.Handle != mail.Handle && note.Handle != message.Handle &&
                note.Body.Handle != mail.Body.Handle && note.Body.Handle != message.Body.Handle,
                "Notes | Three distinct live windows and native editor handles");
            note.TestCommand(Confirm);
            Check(note.Applied && note.Body.Text == notes + "\r\n" + item, "Notes | Exact Unicode and newline insertion");
            Capture(note, "06-note-inserted.png");
            note.TestCommand(Undo);
            Check(note.Body.Text == notes, "Notes | Undo preserves the accented source");
            Arm(note, note.Body, 0, 4, "🎧");
            note.TestCommand(Confirm);
            Check(note.Applied && note.Body.Text == "🎧" + notes.Substring(4),
                "Notes | A two-unit Unicode character survives replacement");
            note.Review.Text = "New draft";
            note.TestCommand(Undo);
            Check(note.Body.Text == notes && note.Review.Text == "New draft",
                "Notes | Undo must never overwrite a newer draft");
            const string safe = "Check the folder first.";
            Arm(note, note.Body, 0, 4, safe);
            note.Body.Select(1, 4);
            Refused(note, notes, safe, "Guard | Same length, different selection");
            Capture(note, "07-selection-changed.png");
            Arm(note, note.Body, 0, 0, safe);
            note.Body.Select(1, 0);
            note.Body.Select(0, 0);
            Refused(note, notes, safe, "Guard | Caret moved away and returned");
            Arm(note, note.Body, 0, 0, safe);
            note.Body.Text = "Changed";
            note.Body.Text = notes;
            Refused(note, notes, safe, "Guard | Body edited then restored");
            Arm(note, note.Body, 0, 0, safe);
            note.Heading.Focus();
            note.Body.Focus();
            Refused(note, notes, safe, "Guard | Focus changed fields and returned");
            Arm(note, note.Body, 0, 0, safe);
            note.Body.ReadOnly = true;
            Refused(note, notes, safe, "Guard | Read-only after binding");
            note.Body.ReadOnly = false;
            Arm(note, note.Body, notes.Length, 0, safe);
            EventHandler move = delegate { note.Body.Select(0, 0); };
            note.Body.GotFocus += move;
            try { Refused(note, notes, safe, "Guard | Selection moves synchronously during final focus"); }
            finally { note.Body.GotFocus -= move; }
            Arm(note, note.Body, 0, 0, safe);
            note.TestCommand(Keys.Escape);
            Refused(note, notes, safe, "Guard | Escape releases the target without discarding the draft");

            // Identical text and caret cannot make a different top-level window a valid destination.
            mail.Body.Text = notes;
            Arm(note, note.Body, 0, 0, safe);
            Focus(mail, mail.Body, 0, 0);
            Check(!note.HasTarget, "Guard | Switching windows invalidates the pending target");
            Focus(note, note.Body, 0, 0);
            Refused(note, notes, safe, "Guard | Return to old window with the same text and caret");
            Check(mail.Body.Text == notes && message.Body.Text == original, "Guard | No cross-window text transfer");
            Arm(mail, mail.Heading, 0, 5, "First\r\nsecond");
            mail.TestCommand(Confirm);
            Check(!mail.Applied && mail.Heading.Text == "Draft timeline" && mail.Review.Text == "First\r\nsecond",
                "Guard | Reject multiline content for a single-line subject");
            mail.Review.Text = new string('a', 240);
            mail.TestCommand(Confirm);
            Check(!mail.Applied && mail.Heading.Text == "Draft timeline",
                "Guard | Reject overflow before the native control can truncate");
            mail.TestCommand(Keys.Escape);
            mail.Heading.UseSystemPasswordChar = true;
            Focus(mail, mail.Heading, 0, 0);
            mail.TestCommand(Keys.F2);
            Check(!mail.HasTarget, "Guard | Do not bind a password-marked field");
            mail.Heading.UseSystemPasswordChar = false;
            Focus(message, message.Heading, 0, 0);
            message.TestCommand(Keys.F2);
            Check(!message.HasTarget, "Guard | Conversation labels are never insertion targets");
            Arm(message, message.Body, 0, original.Length, original);
            Refused(message, original, original, "Guard | Identical replacement is a no-op");
            message.Review.Text = "Meet after six?";
            message.TestCommand(Confirm);
            Check(message.Applied && message.Body.Text == "Meet after six?",
                "Recovery | Edit the draft after a no-op and confirm explicitly");
            message.TestCommand(Undo);
            Check(message.Body.Text == original, "Recovery | Undo still restores the original");
            if (Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") == "github-hosted" &&
                Environment.GetEnvironmentVariable("RUNNER_OS") == "Windows" &&
                Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true")
                StyleChecks(message, mail, note);
            Result.passed = true;
        }
    }
}
