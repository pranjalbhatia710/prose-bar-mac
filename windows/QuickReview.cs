using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace ProseWindows
{
    // Only keep the window identity for the lifetime of a visible review. Never
    // ask the other app for its title, focused control, selection or contents.
    internal sealed class QuickOrigin
    {
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint process);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern bool IsWindowEnabled(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hwnd);
        [DllImport("user32.dll")] internal static extern bool SetForegroundWindow(IntPtr hwnd);
        [DllImport("kernel32.dll")] private static extern uint GetCurrentProcessId();

        internal readonly IntPtr Window;
        private readonly uint process, thread;
        private QuickOrigin(IntPtr window, uint pid, uint tid)
        {
            Window = window;
            process = pid;
            thread = tid;
        }

        internal static QuickOrigin Capture()
        {
            IntPtr hwnd = Native.GetForegroundWindow();
            if (hwnd == IntPtr.Zero) return null;
            uint pid;
            uint tid = GetWindowThreadProcessId(hwnd, out pid);
            if (tid == 0 || pid == 0 || pid == GetCurrentProcessId()) return null;
            QuickOrigin origin = new QuickOrigin(hwnd, pid, tid);
            return origin.Current() && Native.GetForegroundWindow() == hwnd ? origin : null;
        }

        private bool Current()
        {
            uint pid;
            return IsWindowVisible(Window) && IsWindowEnabled(Window) && !IsIconic(Window) &&
                GetWindowThreadProcessId(Window, out pid) == thread && pid == process;
        }

        internal void ReturnFrom(IntPtr review)
        {
            // Windows can decline the request. Never force focus, retry, or paste.
            if (Current() && Native.GetForegroundWindow() == review)
                SetForegroundWindow(Window);
        }
    }

    internal sealed partial class Workspace
    {
        private Writer quick;
        internal bool SettingsVisible;
        internal bool QuickEnabled { get { return quick != null && quick.ShortcutActive; } }

        internal bool SetQuickEnabled(bool enable)
        {
            if (Program.IsFixture && !QuickChecks.Running) return false;
            if (enable && quick == null) quick = new Writer(this);
            return quick == null || quick.SetShortcut(enable);
        }

        internal void CloseQuickReview()
        {
            if (quick == null) return;
            quick.ShutDownReview();
            quick = null;
        }

        internal Writer QuickFixture
        {
            get { return QuickChecks.Running ? quick : null; }
        }
    }

    internal sealed partial class Writer
    {
        private const int HotKeyId = 0x5052, HotKeyMessage = 0x0312;
        private const uint CtrlAlt = 0x0003, NoRepeat = 0x4000, SpaceKey = 0x20;
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool UnregisterHotKey(IntPtr window, int id);

        private readonly bool compact;
        private IntPtr registeredWindow;
        private QuickOrigin origin;
        private bool dismissing;
        internal bool ShortcutActive { get { return registeredWindow != IntPtr.Zero; } }

        // A separate top-level form keeps the three ordinary drafts and the
        // insertion machinery entirely outside the global shortcut path.
        internal Writer(Workspace owner)
        {
            workspace = owner;
            compact = true;
            Text = "Prose  /  Quick Review";
            AutoScaleMode = AutoScaleMode.None;
            StartPosition = FormStartPosition.Manual;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            ShowIcon = false;
            ShowInTaskbar = false;
            MinimizeBox = MaximizeBox = false;
            BackColor = Paper;
            Font = Face(15, false);
            ClientSize = new Size(580, 335);
            Surface.Dock = DockStyle.Fill;
            Surface.BackColor = Paper;
            Controls.Add(Surface);

            SetUpMark();
            AddLabel("Quick Review", 71, 12, 226, 43, 24, Ink, true);
            speechLabel = AddLabel("", 293, 17, 256, 30, 12, Muted, true, true);
            Spot = AddLabel("Type here or press F8 or Ctrl+Alt+Space to start and stop dictation.",
                29, 59, 521, 24, 14, Muted, false);
            Box(Review, 31, 94, 518, 101, "Quick Review draft", true, 0);
            microphone = Command("Dictate   F8", 30, 209, 130, SpeechButton, false);
            Command("Hide   Esc", 172, 209, 119, delegate { DismissReview(true); }, false);
            insert = Command("Copy and hide   Ctrl+Enter", 303, 209, 247, CopyAndHide, true);
            insert.Enabled = false;
            Status = AddLabel("", 29, 255, 523, 43, 14, Ink, false);
            Status.AccessibleName = "Quick Review status";
            AddLabel("Paste yourself. Windows clipboard history or sync may keep a copy.",
                29, 298, 526, 28, 13, Muted, false);
            Review.TextChanged += delegate { RefreshInsert(); };
            Deactivate += delegate { DismissReview(false); };
            FormClosing += delegate(object sender, FormClosingEventArgs e)
            {
                if (e.CloseReason != CloseReason.UserClosing) return;
                e.Cancel = true;
                DismissReview(true);
            };
            HandleDestroyed += delegate { registeredWindow = IntPtr.Zero; };
            WireSpeech();
        }

        internal bool SetShortcut(bool enabled)
        {
            if (!compact || (Program.IsFixture && !QuickChecks.Running)) return false;
            if (enabled == ShortcutActive) return true;
            if (!enabled)
            {
                if (!UnregisterHotKey(registeredWindow, HotKeyId)) return false;
                registeredWindow = IntPtr.Zero;
                DismissReview(false);
                return true;
            }
            IntPtr window = Handle;
            if (!RegisterHotKey(window, HotKeyId, CtrlAlt | NoRepeat, SpaceKey)) return false;
            registeredWindow = window;
            return true;
        }

        internal void ShutDownReview()
        {
            if (!compact || IsDisposed) return;
            DismissReview(false);
            SetShortcut(false);
            captureLimit.Dispose();
            limit.Dispose();
            Heading.Dispose();
            Body.Dispose();
            Dispose();
        }

        protected override void WndProc(ref Message message)
        {
            if (compact && message.Msg == HotKeyMessage)
            {
                // The fixture dispatches the handler directly. No actual user
                // input, including a system shortcut, can drive the fixture.
                if (!Program.IsFixture) DispatchShortcut(message);
                return;
            }
            base.WndProc(ref message);
        }

        private void DispatchShortcut(Message message)
        {
            if (!ShortcutActive || message.HWnd != registeredWindow || message.Msg != HotKeyMessage ||
                message.WParam.ToInt64() != HotKeyId || (message.LParam.ToInt64() & ~0x4000L) !=
                    (((long)SpaceKey << 16) | CtrlAlt) || workspace.SettingsVisible || dismissing)
                return;
            if (Visible)
            {
                if (InScope(Review)) ToggleSpeech();
                return;
            }
            QuickOrigin source = QuickOrigin.Capture();
            if (source == null || (Program.IsFixture && !QuickChecks.Owns(source.Window))) return;
            Rectangle area = Screen.FromHandle(source.Window).WorkingArea;
            Location = new Point(area.Left + Math.Max(0, (area.Width - Width) / 2),
                area.Top + Math.Max(0, (area.Height - Height) / 2));
            SpeechChoiceChanged(false);
            Say(Review.TextLength == 0 ?
                "Prose does not read the other app. Esc hides this panel and keeps your draft." :
                "This draft was kept from an earlier review. Check it before copying.", false);
            if (Native.GetForegroundWindow() != source.Window) return;
            origin = source;
            draftVersion++;
            RefreshInsert();
            Show();
            Activate();
            Review.Focus();
            if (!InScope(Review)) DismissReview(false);
            else MarkReview();
        }

        private bool QuickCommand(Keys keys)
        {
            if (keys == Keys.Escape) DismissReview(true);
            else if (keys == (Keys.Control | Keys.Enter)) CopyAndHide();
            else if (keys == Keys.F4)
                Say("Esc keeps this draft. In a Prose editor, press F4 for speech and shortcut settings.", false);
            else if (keys == Keys.F8)
            {
                if (InScope(Review)) ToggleSpeech();
            }
            else return false;
            return true;
        }

        private void CopyAndHide()
        {
            QuickOrigin source = origin;
            if (source == null || dismissing || !Visible || !InScope(Review)) return;
            if (heldSpeech != null) { Say(HeldHint,true); return; }
            if (Busy) { Say("Finish dictation and read the words before copying.", true); return; }
            string approved = Review.Text;
            if (String.IsNullOrWhiteSpace(approved)) { Say("Type or dictate a draft first.", true); return; }
            try
            {
                if (Program.IsFixture && !QuickChecks.AllowFixtureClipboard(this, source.Window, approved))
                    QuickChecks.CopyToMemory(approved);
                else
                {
                    Clipboard.SetText(approved, TextDataFormat.UnicodeText);
                    if (Program.IsFixture) QuickChecks.RecordFixtureCopy();
                }
            }
            catch (ExternalException)
            {
                Say("Windows clipboard busy. Your draft is still here. Try Ctrl+Enter again.", true);
                return;
            }
            // Clipboard ownership can run a nested message loop. Never clear a
            // newer draft or move focus if the user already switched windows.
            if (origin != source || !Visible || !InScope(Review) || Review.Text != approved) return;
            Review.Clear();
            Review.ClearUndo();
            DismissReview(true);
        }

        private void DismissReview(bool restore)
        {
            if (dismissing || origin == null) return;
            dismissing = true;
            QuickOrigin source = origin;
            origin = null;
            try
            {
                if (Busy) StopSpeech(true);
                draftVersion++;
                ForgetHeldSpeech();
                RefreshInsert();
                if (restore && Visible && InScope(Review)) source.ReturnFrom(Handle);
                Hide();
            }
            finally { dismissing = false; }
        }
    }
}
