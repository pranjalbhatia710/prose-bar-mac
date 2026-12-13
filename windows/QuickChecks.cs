using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Windows.Forms;

namespace ProseWindows
{
    internal sealed partial class Writer
    {
        internal void CheckShortcut()
        {
            if (!compact || !QuickChecks.Running) throw new InvalidOperationException();
            // A direct call to our own dispatcher. Never inject keyboard input.
            DispatchShortcut(Message.Create(Handle, HotKeyMessage, new IntPtr(HotKeyId),
                new IntPtr(((long)SpaceKey << 16) | CtrlAlt)));
        }
    }

    [DataContract]
    internal sealed class QuickReport
    {
        [DataMember] public string scope = "The initial checks use real shortcut registration and a separate native process with direct command dispatch and an in-memory copy destination. The optional clipboard field reports a second, isolated native paste test separately. No keyboard injection or microphone.";
        [DataMember] public QuickClipboardReport clipboard = new QuickClipboardReport();
        [DataMember] public bool passed = false, registered = false, externalForeground = false;
        [DataMember] public bool returnedAfterEscape = false, returnedAfterCopy = false, childUnchanged = false;
        [DataMember] public int explicitCopies = 0;
        [DataMember] public string failure = "";
        [DataMember] public List<string> checks = new List<string>();
    }

    internal static partial class QuickChecks
    {
        private static readonly string Evidence = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "evidence");
        private static readonly QuickReport Result = new QuickReport();
        private static Process child;
        private static IntPtr source;
        private static bool rejectCopy;
        private static string captured;
        internal static bool Running { get; private set; }

        internal static bool Owns(IntPtr window)
        {
            return Running && child != null && !child.HasExited && window != IntPtr.Zero && window == source;
        }

        internal static void CopyToMemory(string text)
        {
            if (!Running) throw new InvalidOperationException("The copy fixture is inactive.");
            if (rejectCopy) throw new ExternalException("Synthetic clipboard conflict.");
            captured = text;
            Result.explicitCopies++;
        }

        private static void Check(bool condition, string description)
        {
            if (!condition) throw new InvalidOperationException(description);
            Result.checks.Add(description);
        }

        internal static int Run(bool origin)
        {
            if (!Program.IsFixture || Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted" ||
                Environment.GetEnvironmentVariable("RUNNER_OS") != "Windows" ||
                Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true") return 2;
            if (origin) return Environment.GetEnvironmentVariable("PROSE_QUICK_CHILD") == null ?
                OriginWindow() : RunPasteReceiver();
            Running = true;
            Directory.CreateDirectory(Evidence);
            try
            {
                using (Workspace workspace = new Workspace())
                {
                    Writer main = workspace.Open(0);
                    main.BeginInvoke((Action)delegate
                    {
                        try
                        {
                            Exercise(workspace, main);
                            RunClipboardCheck(workspace, main);
                            Result.passed = Result.clipboard.status != "failed";
                        }
                        catch (Exception error) { Result.failure = error.GetType().Name + " " + error.Message; }
                        finally
                        {
                            workspace.CloseQuickReview();
                            workspace.ExitThread();
                        }
                    });
                    Application.Run(workspace);
                }
            }
            catch (Exception error)
            {
                Result.passed = false;
                Result.failure = error.GetType().Name + " " + error.Message;
            }
            finally
            {
                Running = false;
                if (child != null)
                {
                    if (!child.HasExited)
                    {
                        try { child.Kill(); }
                        catch (InvalidOperationException) { }
                        child.WaitForExit(2000);
                    }
                    child.Dispose();
                }
            }
            using (FileStream file = File.Create(Path.Combine(Evidence, "quick.json")))
                new DataContractJsonSerializer(typeof(QuickReport)).WriteObject(file, Result);
            return Result.passed ? 0 : 1;
        }

        // This process checks its own invented text. It returns only an exit code.
        private static int OriginWindow()
        {
            using (Form form = new Form())
            using (Timer lifetime = new Timer { Interval = 25000 })
            {
                const string sentence = "Leave these invented words in the other app.";
                form.Text = "Local writing fixture";
                form.ClientSize = new Size(408, 126);
                TextBox box = new TextBox { Text = sentence, Dock = DockStyle.Fill, Multiline = true };
                bool changed = false, expired = false;
                box.TextChanged += delegate { changed = true; };
                form.Controls.Add(box);
                lifetime.Tick += delegate { expired = true; form.Close(); };
                form.Shown += delegate
                {
                    box.Focus();
                    box.Select(6, 5);
                    lifetime.Start();
                };
                form.FormClosing += delegate { changed |= box.Text != sentence; };
                Application.Run(form);
                return expired ? 4 : changed ? 3 : 0;
            }
        }

        private static bool Until(Func<bool> ready)
        {
            Stopwatch clock = Stopwatch.StartNew();
            do
            {
                Application.DoEvents();
                if (ready()) return true;
                System.Threading.Thread.Sleep(12);
            } while (clock.ElapsedMilliseconds < 2400);
            return false;
        }

        private static bool IsOrigin()
        {
            return Owns(source) && Native.GetForegroundWindow() == source;
        }

        private static void Summon(Writer quick)
        {
            Check(IsOrigin(), "The separate fixture owns the foreground before invocation");
            quick.CheckShortcut();
            Check(Until(() => quick.Visible && quick.InScope(quick.Review)) && !quick.HasTarget,
                "Quick Review owns focus without any insertion target");
        }

        private static void Exercise(Workspace workspace, Writer main)
        {
            const string previous = "Keep my unsubmitted message.";
            const string draft = "Friday after six might work.";
            main.Body.Text = "An ordinary reply.";
            WindowChecks.Focus(main, main.Body, 0, 2);
            main.TestCommand(Keys.F2);
            main.Review.Text = previous;
            Check(!workspace.QuickEnabled, "The global shortcut is off initially");
            Result.registered = workspace.SetQuickEnabled(true);
            Check(Result.registered, "Windows accepted Ctrl+Alt+Space registration");
            Writer quick = workspace.QuickFixture;
            quick.CheckShortcut();
            Check(!quick.Visible && main.HasTarget && main.Review.Text == previous,
                "The global chord leaves an ordinary Prose editor alone");
            Writer competitor = new Writer(workspace);
            try { Check(!competitor.SetShortcut(true), "A competing window cannot register the reserved chord"); }
            finally { competitor.ShutDownReview(); }

            child = Process.Start(new ProcessStartInfo(Application.ExecutablePath, "--quick-origin")
            {
                UseShellExecute = false,
                WorkingDirectory = AppDomain.CurrentDomain.BaseDirectory
            });
            Check(Until(delegate
            {
                if (child.HasExited) return false;
                child.Refresh();
                source = child.MainWindowHandle;
                return source != IntPtr.Zero;
            }), "A separate native writing process opened its own window");
            if (Native.GetForegroundWindow() == main.Handle)
                QuickOrigin.SetForegroundWindow(source);
            Result.externalForeground = Until(IsOrigin);
            Check(Result.externalForeground && !main.HasTarget, "The old in-app target expired on focus loss");
            Summon(quick);
            quick.TestCommand(Keys.Control | Keys.Enter);
            Check(quick.Visible && Result.explicitCopies == 0, "Blank confirmation cannot copy");
            quick.Review.Text = draft;
            quick.TestCommand(Keys.Escape);
            Result.returnedAfterEscape = Until(IsOrigin);
            Check(Result.returnedAfterEscape && !quick.Visible && quick.Review.Text == draft &&
                Result.explicitCopies == 0, "Esc returns focus with the draft retained and no copy");

            Summon(quick);
            Check(quick.Review.Text == draft && main.Review.Text == previous, "Ordinary and compact drafts are independent");
            quick.TestCommand(Keys.Control | Keys.Enter,queued:true);
            quick.TestCommand(Keys.Control | Keys.Enter,repeat:true);
            Check(quick.Visible && Result.explicitCopies == 0 && quick.Review.Text == draft,
                  "A repeated or pre-display confirmation cannot copy a retained draft");
            using (Bitmap image = WindowChecks.CaptureClient(quick))
                image.Save(Path.Combine(Evidence, "09-quick-review.png"), ImageFormat.Png);
            rejectCopy = true;
            quick.TestCommand(Keys.Control | Keys.Enter);
            rejectCopy = false;
            Check(quick.Visible && quick.Review.Text == draft && Result.explicitCopies == 0,
                "A simulated clipboard conflict keeps Quick Review open");
            quick.TestCommand(Keys.Control | Keys.Enter);
            Result.returnedAfterCopy = Until(IsOrigin);
            Check(Result.returnedAfterCopy && !quick.Visible && quick.Review.TextLength == 0 &&
                Result.explicitCopies == 1 && captured == draft, "Confirmation copies once to memory and returns focus");
            quick.TestCommand(Keys.Control | Keys.Enter);
            Check(Result.explicitCopies == 1, "A stale confirmation cannot copy again");

            Summon(quick);
            quick.Review.Text = "Another unsent draft.";
            QuickOrigin.SetForegroundWindow(source);
            Check(Until(() => IsOrigin() && !quick.Visible) && quick.Review.Text == "Another unsent draft." &&
                Result.explicitCopies == 1, "Losing focus hides without copying and keeps the next draft");
            Check(workspace.SetQuickEnabled(false) && !workspace.QuickEnabled, "Windows released the shortcut");
            quick.CheckShortcut();
            Check(IsOrigin() && !quick.Visible && main.Body.Text == "An ordinary reply." && main.Review.Text == previous,
                "Disabled shortcut cannot reopen or overwrite either original");
            Check(child.CloseMainWindow() && child.WaitForExit(3000), "The synthetic child exited normally");
            Result.childUnchanged = child.ExitCode == 0;
            Check(Result.childUnchanged, "The child verified its own text never changed");
        }
    }
}
