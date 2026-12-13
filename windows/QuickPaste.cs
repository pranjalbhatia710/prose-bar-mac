using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Windows.Forms;

namespace ProseWindows
{
    [DataContract]
    internal sealed class QuickClipboardReport
    {
        [DataMember] public string status = "unsupported-session", failure = "";
        [DataMember] public bool copied = false, returned = false, pasted = false, undone = false, cleared = false;
        [DataMember] public long elapsedMs = 0;
    }

    // This additional pass is isolated from the original 23 in-memory checks.
    // No product command opens the receiver. Only the receiver invokes Paste.
    internal static partial class QuickChecks
    {
        private const string Take = "Friday after six might work.";
        private const string Greeting = "Hi Jo,\r\n\r\n";
        private const string OldLine = "I am free on Friday.";
        private static readonly string QuickDir = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "quick");
        private static Writer approvedWriter;
        private static uint emptySequence, copySequence;
        private static string ticket;
        private static readonly Stopwatch Budget = new Stopwatch();

        [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
        [DllImport("user32.dll")] private static extern int CountClipboardFormats();
        [DllImport("user32.dll")] private static extern IntPtr GetClipboardOwner();
        [DllImport("user32.dll")] private static extern bool OpenClipboard(IntPtr window);
        [DllImport("user32.dll")] private static extern bool CloseClipboard();
        [DllImport("user32.dll")] private static extern bool EmptyClipboard();
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
        [DllImport("kernel32.dll")] private static extern uint GetCurrentProcessId();

        private static bool PublicRunner()
        {
            return Program.IsFixture && Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") == "github-hosted" &&
                Environment.GetEnvironmentVariable("RUNNER_OS") == "Windows" &&
                Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true" &&
                Environment.GetEnvironmentVariable("GITHUB_WORKFLOW") == "Prose Windows lab" &&
                Environment.GetEnvironmentVariable("GITHUB_JOB") == "windows" &&
                Environment.GetEnvironmentVariable("GITHUB_EVENT_NAME") == "workflow_dispatch" &&
                Environment.GetEnvironmentVariable("GITHUB_REPOSITORY") == "pranjalbhatia710/prose-bar-mac" &&
                Environment.GetEnvironmentVariable("GITHUB_ACTOR") == "pranjalbhatia710" &&
                Environment.GetEnvironmentVariable("GITHUB_REF") == "refs/heads/codex/main" &&
                Environment.GetEnvironmentVariable("PROSE_QUICK_PASTE") == "public";
        }

        private static bool EmptyAt(IntPtr window, uint sequence)
        {
            if (GetClipboardSequenceNumber() != sequence)
            {
                Result.clipboard.status = "unsupported-occupied";
                return false;
            }
            if (!OpenClipboard(window))
            {
                Result.clipboard.status = "unsupported-busy";
                return false;
            }
            try
            {
                if (GetClipboardSequenceNumber() == sequence && CountClipboardFormats() == 0) return true;
                Result.clipboard.status = "unsupported-occupied";
                return false;
            }
            finally { CloseClipboard(); }
        }

        private static bool SameClipboard(uint sequence, uint pid)
        {
            if (sequence == 0 || GetClipboardSequenceNumber() != sequence) return false;
            IntPtr owner = GetClipboardOwner();
            uint actual;
            return owner != IntPtr.Zero && GetWindowThreadProcessId(owner, out actual) != 0 && actual == pid &&
                GetClipboardSequenceNumber() == sequence;
        }

        internal static bool AllowFixtureClipboard(Writer caller, IntPtr recipient, string text)
        {
            if (approvedWriter == null) return false;
            if (!Running || !PublicRunner() || caller != approvedWriter || !Owns(recipient) ||
                text != Take || copySequence != 0 || !caller.InScope(caller.Review) ||
                !EmptyAt(caller.Handle, emptySequence) || GetClipboardSequenceNumber() != emptySequence)
                throw new InvalidOperationException("The isolated copy preconditions changed.");
            approvedWriter = null;
            return true;
        }

        internal static void RecordFixtureCopy()
        {
            uint current = GetClipboardSequenceNumber();
            if (!Running || current == emptySequence || !SameClipboard(current, GetCurrentProcessId()))
                throw new InvalidOperationException("Could not establish clipboard ownership.");
            copySequence = current;
            Result.clipboard.copied = true;
        }

        private static bool ClearOwnCopy(IntPtr window)
        {
            uint pid = GetCurrentProcessId();
            if (!SameClipboard(copySequence, pid) || !OpenClipboard(window)) return false;
            try
            {
                return SameClipboard(copySequence, pid) && EmptyClipboard() && CountClipboardFormats() == 0;
            }
            finally { CloseClipboard(); }
        }

        private static string Shot(string scene)
        {
            return Path.Combine(QuickDir, ticket + "-" + scene + ".png");
        }

        private static string Signal { get { return Path.Combine(QuickDir, ticket + ".ready"); } }

        private static void SaveFrame(Bitmap image, string scene)
        {
            if (image.Width != 580 || image.Height != 335) throw new InvalidDataException("Unexpected client size.");
            string path = Shot(scene);
            image.Save(path + ".tmp", ImageFormat.Png);
            File.Move(path + ".tmp", path);
        }

        private static void AwaitStep(Func<bool> ready, string step)
        {
            while (Budget.ElapsedMilliseconds < 8500)
            {
                Application.DoEvents();
                if (ready()) return;
                if (child.HasExited) break;
                System.Threading.Thread.Sleep(10);
            }
            throw new InvalidOperationException("Incomplete step " + step +
                (child.HasExited ? " receiver code " + child.ExitCode : " deadline"));
        }

        private static void Hold(int milliseconds)
        {
            long until = Budget.ElapsedMilliseconds + milliseconds;
            AwaitStep(() => Budget.ElapsedMilliseconds >= until, "reading pause");
        }

        // Use one monotonic clock. A frame enters the film when it has been
        // fully published by the app or the separate receiving process.
        private static void AddFrame(Recording film, Stopwatch clock, string scene)
        {
            string path = Shot(scene);
            AwaitStep(() => File.Exists(path), scene);
            if (!clock.IsRunning) clock.Start();
            film.frames.Add(new Frame { file = Path.GetFileName(path), scene = scene,
                ms = clock.ElapsedMilliseconds, reviewLength = scene == "quick-review" ? Take.Length : 0 });
        }

        private static void RunClipboardCheck(Workspace workspace, Writer main)
        {
            if (!Running || !PublicRunner() || !Result.childUnchanged || !child.HasExited) return;
            Budget.Restart();
            QuickClipboardReport report = Result.clipboard;
            emptySequence = GetClipboardSequenceNumber();
            if (!EmptyAt(main.Handle, emptySequence)) return;
            report.status = "failed";
            child.Dispose();
            child = null;
            source = IntPtr.Zero;
            Recording film = new Recording {
                sample = Take, label = "Synthetic draft  /  two native processes",
                source = "Separate hosted Windows test windows. Scripted shortcut and confirmation, real system clipboard. Only the synthetic receiver invokes Paste and Undo. No global keystrokes or microphone."
            };
            Stopwatch clock = new Stopwatch();
            try
            {
                workspace.CloseQuickReview();
                if (!workspace.SetQuickEnabled(true)) throw new InvalidOperationException("Fresh shortcut unavailable.");
                Writer quick = workspace.QuickFixture;
                ticket = Guid.NewGuid().ToString("N");
                Directory.CreateDirectory(QuickDir);
                ProcessStartInfo start = new ProcessStartInfo(Application.ExecutablePath, "--quick-origin")
                {
                    UseShellExecute = false, WorkingDirectory = AppDomain.CurrentDomain.BaseDirectory
                };
                start.EnvironmentVariables["PROSE_QUICK_CHILD"] = ticket;
                start.EnvironmentVariables["PROSE_QUICK_WRITER"] = GetCurrentProcessId().ToString(CultureInfo.InvariantCulture);
                child = Process.Start(start);
                AwaitStep(delegate
                {
                    child.Refresh();
                    source = child.MainWindowHandle;
                    return source != IntPtr.Zero;
                }, "receiver launch");
                if (Native.GetForegroundWindow() == main.Handle) QuickOrigin.SetForegroundWindow(source);
                AwaitStep(IsOrigin, "receiver focus");
                AddFrame(film, clock, "quick-receiver");
                Hold(940);
                if (!IsOrigin()) throw new InvalidOperationException("Receiver left the foreground.");
                quick.CheckShortcut();
                AwaitStep(() => quick.Visible && quick.InScope(quick.Review), "review focus");
                if (quick.Review.TextLength != 0 || quick.HasTarget)
                    throw new InvalidOperationException("Expected a fresh review.");
                quick.Review.Text = Take;
                quick.Review.Select(Take.Length, 0);
                using (Bitmap image = WindowChecks.CaptureClient(quick))
                {
                    if (quick.Review.Text != Take || !quick.InScope(quick.Review))
                        throw new InvalidOperationException("Unexpected review.");
                    SaveFrame(image, "quick-review");
                }
                AddFrame(film, clock, "quick-review");
                Hold(1260);
                approvedWriter = quick;
                quick.TestCommand(Keys.Control | Keys.Enter);
                if (!report.copied || quick.Visible || quick.Review.TextLength != 0)
                    throw new InvalidOperationException("Copy and hide did not finish.");
                film.approved = true;
                AwaitStep(IsOrigin, "return to receiver");
                report.returned = true;
                if (!SameClipboard(copySequence, GetCurrentProcessId()))
                    throw new InvalidOperationException("Clipboard ownership changed before return.");
                File.WriteAllText(Signal + ".tmp", copySequence.ToString(CultureInfo.InvariantCulture));
                File.Move(Signal + ".tmp", Signal);
                AddFrame(film, clock, "quick-copy");
                AddFrame(film, clock, "quick-paste");
                report.pasted = true;
                AddFrame(film, clock, "quick-undo");
                report.undone = film.undoVerified = true;
                AwaitStep(() => child.HasExited, "receiver exit");
                if (child.ExitCode != 0) throw new InvalidOperationException("Receiver did not verify its original.");
                film.elapsedMs = clock.ElapsedMilliseconds;
            }
            catch (Exception error)
            {
                report.failure = error is InvalidOperationException ? error.Message : error.GetType().Name;
            }
            finally
            {
                approvedWriter = null;
                if (copySequence != 0) report.cleared = ClearOwnCopy(main.Handle);
                if (child != null)
                {
                    if (!child.HasExited)
                    {
                        try { child.Kill(); }
                        catch (InvalidOperationException) { }
                        child.WaitForExit(250);
                    }
                    child.Dispose();
                    child = null;
                }
                if (ticket != null && File.Exists(Signal)) File.Delete(Signal);
                report.elapsedMs = Budget.ElapsedMilliseconds;
            }
            if (report.failure.Length > 0) return;
            if (!report.cleared) { report.failure = "The clipboard changed. No unrelated data was removed."; return; }
            film.passed = true;
            using (FileStream file = File.Create(Path.Combine(QuickDir, "frames.json")))
                new DataContractJsonSerializer(typeof(Recording)).WriteObject(file, film);
            report.status = "passed";
        }

        private static Label ReceiverLabel(Panel page, string text, int y, int h, int size, bool bold)
        {
            Label label = new Label { Text = text, ForeColor = Color.FromArgb(35, 47, 63),
                Font = new Font("Segoe UI", size, bold ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel) };
            label.SetBounds(29, y, 526, h);
            page.Controls.Add(label);
            return label;
        }

        private static int RunPasteReceiver()
        {
            Guid id;
            uint parent;
            ticket = Environment.GetEnvironmentVariable("PROSE_QUICK_CHILD");
            if (!PublicRunner() || !Guid.TryParseExact(ticket, "N", out id) ||
                !UInt32.TryParse(Environment.GetEnvironmentVariable("PROSE_QUICK_WRITER"), out parent) ||
                parent == 0 || parent == GetCurrentProcessId() || !Directory.Exists(QuickDir)) return 8;
            using (Form form = new Form())
            using (Timer timer = new Timer { Interval = 22 })
            {
                form.Text = "Synthetic reply editor";
                form.FormBorderStyle = FormBorderStyle.FixedDialog;
                form.StartPosition = FormStartPosition.CenterScreen;
                form.AutoScaleMode = AutoScaleMode.None;
                form.ClientSize = new Size(580, 335);
                Panel page = new Panel { Dock = DockStyle.Fill, BackColor = Color.FromArgb(245, 248, 249) };
                form.Controls.Add(page);
                ReceiverLabel(page, "Reply to Jo", 21, 41, 25, true);
                ReceiverLabel(page, "SEPARATE WINDOWS TEST EDITOR", 64, 26, 13, true);
                TextBox box = new TextBox { Text = Greeting + OldLine, Multiline = true, HideSelection = false,
                    Font = new Font("Segoe UI", 18, FontStyle.Regular, GraphicsUnit.Pixel),
                    ForeColor = Color.FromArgb(35, 47, 63), BackColor = Color.White, BorderStyle = BorderStyle.None };
                Panel frame = new Panel { BackColor = Color.White };
                frame.SetBounds(30, 99, 520, 130);
                box.SetBounds(15, 12, 490, 104);
                frame.Controls.Add(box);
                page.Controls.Add(frame);
                Label status = ReceiverLabel(page, "The selected words are still in this editor.", 252, 63, 15, false);
                Stopwatch elapsed = Stopwatch.StartNew();
                int stage = 0, result = 9;
                long next = 0;
                uint sequence = 0;
                form.Shown += delegate
                {
                    box.Focus();
                    box.Select(Greeting.Length, OldLine.Length);
                    timer.Start();
                };
                timer.Tick += delegate
                {
                    if (elapsed.ElapsedMilliseconds >= 8500) { timer.Stop(); form.Close(); return; }
                    if (elapsed.ElapsedMilliseconds < next || (stage == 1 && !File.Exists(Signal))) return;
                    if (Native.GetForegroundWindow() != form.Handle || !box.Focused) return;
                    try
                    {
                        string scene;
                        if (stage <= 2 && (box.Text != Greeting + OldLine || box.SelectionStart != Greeting.Length ||
                            box.SelectionLength != OldLine.Length))
                            throw new InvalidOperationException();
                        if (stage == 0)
                        {
                            scene = "quick-receiver";
                        }
                        else if (stage == 1)
                        {
                            sequence = UInt32.Parse(File.ReadAllText(Signal), CultureInfo.InvariantCulture);
                            if (!SameClipboard(sequence, parent)) throw new InvalidOperationException();
                            status.Text = "The copy is ready. The selected words have not changed.";
                            scene = "quick-copy";
                        }
                        else if (stage == 2)
                        {
                            if (!SameClipboard(sequence, parent)) throw new InvalidOperationException();
                            box.Paste();
                            if (!SameClipboard(sequence, parent) || box.Text != Greeting + Take || !box.CanUndo)
                                throw new InvalidOperationException();
                            status.Text = "This test editor pasted the reviewed draft.";
                            scene = "quick-paste";
                        }
                        else if (stage == 3)
                        {
                            if (box.Text != Greeting + Take || !box.CanUndo) throw new InvalidOperationException();
                            box.Undo();
                            if (box.Text != Greeting + OldLine) throw new InvalidOperationException();
                            status.Text = "Undo restored the original reply.";
                            scene = "quick-undo";
                        }
                        else
                        {
                            result = box.Text == Greeting + OldLine ? 0 : 7;
                            timer.Stop();
                            form.Close();
                            return;
                        }
                        page.Refresh();
                        using (Bitmap bitmap = new Bitmap(580, 335, PixelFormat.Format32bppRgb))
                        {
                            page.DrawToBitmap(bitmap, page.ClientRectangle);
                            SaveFrame(bitmap, scene);
                        }
                        stage++;
                        next = elapsed.ElapsedMilliseconds + (stage == 2 ? 1030 : stage == 3 ? 1220 : 1040);
                    }
                    catch (Exception)
                    {
                        result = 10 + stage;
                        timer.Stop();
                        form.Close();
                    }
                };
                Application.Run(form);
                return result;
            }
        }
    }
}
