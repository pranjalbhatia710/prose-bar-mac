using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text;
using System.Windows.Forms;

namespace ProseWindows
{
    // Only applies to this process's demonstration or test message loop. Incoming
    // keyboard and mouse input must not add someone else's text to a capture.
    internal sealed class FixtureInput : IMessageFilter
    {
        public bool PreFilterMessage(ref Message message)
        {
            return (message.Msg >= 0x0100 && message.Msg <= 0x0109) ||
                (message.Msg >= 0x0200 && message.Msg <= 0x020E) ||
                message.Msg == 0x0302; // WM_PASTE
        }
    }

    [DataContract]
    internal sealed class Frame
    {
        [DataMember] public string file;
        [DataMember] public string scene;
        [DataMember] public long ms;
        [DataMember] public int reviewLength;
    }

    [DataContract]
    internal sealed class Recording
    {
        [DataMember] public bool passed = false;
        [DataMember] public string failure = "";
        [DataMember] public string source = "Timed WinForms client captures. Scripted WM_CHAR input to the focused Review control, no microphone or system keyboard.";
        [DataMember] public string sample = Demo.Phrase;
        [DataMember] public string startedUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
        [DataMember] public long elapsedMs = 0;
        [DataMember] public List<Frame> frames = new List<Frame>();
        [DataMember(EmitDefaultValue = false)] public string label = null;
        [DataMember(EmitDefaultValue = false)] public string syntheticTranscript = null;
        [DataMember(EmitDefaultValue = false)] public long voiceStartMs = 0;
        [DataMember(EmitDefaultValue = false)] public string readingTranscript = null;
        [DataMember(EmitDefaultValue = false)] public string voiceLocale = null;
        [DataMember(EmitDefaultValue = false)] public int voiceRate = 0, voiceMs = 0, deadlineMs = 0;
        [DataMember(EmitDefaultValue = false)] public long prepareMs = 0, decodeMs = 0;
        [DataMember(EmitDefaultValue = false)] public bool approved = false, undoVerified = false;
    }

    internal sealed partial class Demo
    {
        internal const string Phrase = "I might be free Friday after six.";
        private const string Placeholder = "I'm free on Friday.";
        private const Keys Confirm = Keys.Control | Keys.Enter;
        private readonly string directoryPath;
        private readonly bool reading, pace;
        private const string OriginalDraft = "i just wanted to let you know that i will send the revised drawings by noon on Tuesday";
        private const string ChatDraft = "i'll send the revised drawings by noon on Tuesday";
        private const string FormalDraft = "I will send the revised drawings by noon on Tuesday.";
        private readonly Recording recording = new Recording();
        private readonly Stopwatch clock = new Stopwatch();
        private readonly Timer timer = new Timer();
        private readonly Workspace workspace = new Workspace(true);
        private IEnumerator<Beat> script;

        [DllImport("user32.dll", EntryPoint = "SendMessageW", ExactSpelling = true)]
        private static extern IntPtr SendCharacter(IntPtr handle, int id, IntPtr character, IntPtr repeat);

        private sealed class Beat
        {
            internal readonly Writer Window;
            internal readonly string Scene;
            internal readonly int Hold;
            internal Beat(Writer window, string scene, int hold)
            {
                Window = window;
                Scene = scene;
                Hold = hold;
            }
        }

        private Demo(bool spoken)
        {
            reading = spoken && Environment.GetEnvironmentVariable("PROSE_PUBLIC_READING") == "1";
            pace = spoken && !reading && Environment.GetEnvironmentVariable("PROSE_FAST_READING") == "1";
            directoryPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory,
                pace ? "pace" : reading ? "reading" : spoken ? "spoken" : "demo");
            if (!spoken) recording.sample = OriginalDraft;
        }

        internal static int Run(bool spoken)
        {
            Demo demo = new Demo(spoken);
            Directory.CreateDirectory(demo.directoryPath);
            try
            {
                Writer window = demo.workspace.Open(demo.pace ? 1 : 0);
                demo.script = (spoken ? demo.SpokenSteps(window) : demo.Steps(window)).GetEnumerator();
                demo.timer.Tick += delegate { demo.Next(); };
                window.BeginInvoke((Action)demo.Next);
                Application.Run(demo.workspace);
            }
            catch (Exception error)
            {
                demo.recording.passed = false;
                demo.recording.failure = error.GetType().Name + " " + error.Message;
            }
            finally
            {
                demo.timer.Dispose();
                if (demo.script != null) demo.script.Dispose();
                if (spoken) Parakeet.Release();
                demo.workspace.Dispose();
            }
            using (FileStream file = File.Create(Path.Combine(demo.directoryPath, "frames.json")))
                new DataContractJsonSerializer(typeof(Recording)).WriteObject(file, demo.recording);
            return demo.recording.passed ? 0 : 1;
        }

        private void Next()
        {
            timer.Stop();
            try
            {
                if (clock.ElapsedMilliseconds > 45000)
                    throw new TimeoutException("Demo exceeded 45 seconds.");
                if (!script.MoveNext())
                {
                    recording.elapsedMs = clock.ElapsedMilliseconds;
                    WriteTiming();
                    recording.passed = true;
                    workspace.ExitThread();
                    return;
                }
                Beat beat = script.Current;
                if (!clock.IsRunning) clock.Start();
                long ms = clock.ElapsedMilliseconds;
                string file = "frame-" + recording.frames.Count.ToString("D4", CultureInfo.InvariantCulture) + ".png";
                using (Bitmap bitmap = WindowChecks.CaptureClient(beat.Window))
                {
                    if (bitmap.Width != 756 || bitmap.Height != 604)
                        throw new InvalidOperationException("Unexpected change of client dimensions.");
                    bitmap.Save(Path.Combine(directoryPath, file), ImageFormat.Png);
                }
                recording.frames.Add(new Frame {
                    file = file, ms = ms, scene = beat.Scene, reviewLength = beat.Window.Review.TextLength
                });
                timer.Interval = Math.Max(1, beat.Hold - (int)(clock.ElapsedMilliseconds - ms));
                timer.Start();
            }
            catch (Exception error)
            {
                recording.failure = error.GetType().Name + " " + error.Message;
                workspace.ExitThread();
            }
        }

        private void WriteTiming()
        {
            // The final repeated file lets the last hold use its measured duration.
            using (StreamWriter output = new StreamWriter(Path.Combine(directoryPath, "frames.ffconcat"), false, Encoding.ASCII))
            {
                output.WriteLine("ffconcat version 1.0");
                List<Frame> frames = recording.frames;
                for (int n = 0; n < frames.Count; n++)
                {
                    long end = n + 1 < frames.Count ? frames[n + 1].ms : recording.elapsedMs;
                    double duration = (end - frames[n].ms) / 1000.0;
                    if (duration <= 0) throw new InvalidOperationException("Non-increasing capture time.");
                    output.WriteLine("file " + frames[n].file);
                    output.WriteLine("duration " + duration.ToString("0.000", CultureInfo.InvariantCulture));
                }
                output.WriteLine("file " + frames[frames.Count - 1].file);
            }
        }

        private static void Assert(bool condition, string reason)
        {
            if (!condition) throw new InvalidOperationException(reason);
        }

        private static IEnumerable<Beat> TypeDraft(Writer window, string scene)
        {
            window.TestCommand(Keys.F2);
            Assert(window.HasTarget && window.Review.TextLength == 0, "Expected a fresh review target.");
            yield return new Beat(window, scene + "-target", 450);
            for (int i = 0; i < OriginalDraft.Length; i++)
            {
                Assert(window.InScope(window.Review), "Review lost keyboard focus.");
                // WM_CHAR to this app's focused EDIT only. No SendKeys or desktop injection.
                SendCharacter(window.Review.Handle, 0x0102, new IntPtr((int)OriginalDraft[i]), new IntPtr(1));
                Assert(window.Review.Text == OriginalDraft.Substring(0, i + 1), "Native typing diverged.");
                yield return new Beat(window, scene + "-typing", i + 1 == OriginalDraft.Length ? 650 : 27);
            }
        }

        private IEnumerable<Beat> ReviewFrames(Writer window, string scene, string expected)
        {
            long start = clock.ElapsedMilliseconds;
            do
            {
                Assert(window.Review.Text == expected && window.StyleActive, "Preview changed during motion.");
                yield return new Beat(window, scene, 16);
            } while (clock.ElapsedMilliseconds - start < 540);
            Assert(window.Review.Text == expected && window.StyleActive, "Incomplete preview.");
            yield return new Beat(window, scene, 965);
        }

        private IEnumerable<Beat> Steps(Writer message)
        {
            recording.label = "Same draft  /  two local styles";
            message.Heading.Text = "Drawings for Jo";
            message.Body.Text = "I'll check and get back to you.";
            string prior = message.Body.Text;
            WindowChecks.Focus(message, message.Body, 0, prior.Length);
            yield return new Beat(message, "message-selection", 850);
            foreach (Beat step in TypeDraft(message, "message")) yield return step;
            message.TestCommand(Keys.F6);
            Assert(message.StyleActive && message.Review.Text == ChatDraft && message.Body.Text == prior, "Message preview failed.");
            foreach (Beat step in ReviewFrames(message, "message-style", ChatDraft)) yield return step;
            message.TestCommand(Confirm);
            Assert(message.Applied && message.Body.Text == ChatDraft, "Message insertion failed.");
            yield return new Beat(message, "message-inserted", 1250);
            message.TestCommand(Keys.Control | Keys.Z);
            Assert(message.Body.Text == prior && message.Review.Text == OriginalDraft, "Message undo failed.");
            yield return new Beat(message, "message-undone", 1450);

            message.TestCommand(Keys.Control | Keys.D2);
            Writer mail = workspace.Open(1);
            const string intro = "Hi Jo,\r\n\r\n";
            const string end = "\r\n\r\nThanks,\r\nSam";
            string original = intro + prior + end;
            mail.Heading.Text = "Revised drawings";
            mail.Body.Text = original;
            WindowChecks.Focus(mail, mail.Body, intro.Length, prior.Length);
            yield return new Beat(mail, "email-selection", 850);
            foreach (Beat step in TypeDraft(mail, "email")) yield return step;
            mail.Body.Select(0, 0);
            Assert(!mail.HasTarget, "A moved caret must invalidate the target.");
            yield return new Beat(mail, "email-selection-changed", 1250);
            mail.TestCommand(Confirm);
            Assert(!mail.Applied && mail.Body.Text == original && mail.Review.Text == OriginalDraft,
                "A stale confirmation must leave both fields alone.");
            yield return new Beat(mail, "email-refused", 950);
            WindowChecks.Focus(mail, mail.Body, intro.Length, prior.Length);
            mail.TestCommand(Keys.F2);
            Assert(mail.HasTarget && mail.Review.Text == OriginalDraft, "Draft did not survive re-binding.");
            yield return new Beat(mail, "email-rebound", 770);
            mail.TestCommand(Keys.F6);
            Assert(mail.StyleActive && mail.Review.Text == FormalDraft && mail.Body.Text == original, "Email preview failed.");
            foreach (Beat step in ReviewFrames(mail, "email-style", FormalDraft)) yield return step;
            mail.TestCommand(Confirm);
            Assert(mail.Applied && mail.Body.Text == intro + FormalDraft + end && message.Body.Text == prior,
                "Unexpected result after explicit re-binding.");
            yield return new Beat(mail, "email-inserted", 1600);
            mail.TestCommand(Keys.Control | Keys.Z);
            Assert(mail.Body.Text == original && mail.Review.Text == OriginalDraft, "Email body or draft lost on undo.");
            yield return new Beat(mail, "email-undone", 1470);
        }
    }
}
