using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
#if LOCAL_SPEECH
using System.Speech.Recognition;
#endif

[assembly: System.Reflection.AssemblyTitle("Prose for Windows")]
[assembly: System.Reflection.AssemblyProduct("Prose")]
[assembly: System.Reflection.AssemblyVersion("0.6.0.0")]

namespace ProseWindows
{
    internal static class Program
    {
        internal static bool IsFixture { get; private set; }

        [STAThread]
        private static int Main(string[] args)
        {
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (args.Length == 1 && (args[0] == "--test" || args[0] == "--demo" || args[0] == "--spoken" ||
                args[0] == "--quick-check" || args[0] == "--quick-origin" || args[0] == "--startup-check" ||
                args[0] == "--accent" || args[0] == "--accent-whisper" ||
                args[0] == "--accent-parakeet" || args[0] == "--accent-all"))
            {
                IsFixture = true;
                FixtureInput filter = new FixtureInput();
                Application.AddMessageFilter(filter);
                try
                {
                    if (args[0] == "--startup-check") return StartupCheck.Run();
                    if (args[0] == "--quick-check" || args[0] == "--quick-origin")
                        return QuickChecks.Run(args[0] == "--quick-origin");
                    if (args[0].StartsWith("--accent", StringComparison.Ordinal))
                        return AccentBench.Run(args[0] == "--accent-whisper" || args[0] == "--accent-all",
                            args[0] == "--accent-parakeet" || args[0] == "--accent-all");
                    return args[0] == "--test" ? WindowChecks.Run() : Demo.Run(args[0] == "--spoken");
                }
                finally { Application.RemoveMessageFilter(filter); }
            }
            using (Workspace workspace = new Workspace())
            {
                Writer initial = workspace.Open(0);
                initial.BeginInvoke((Action)initial.Welcome);
                try { Application.Run(workspace); }
                finally { workspace.CloseQuickReview(); workspace.CancelPreparation(); Parakeet.Release(); LocalModel.Release(); }
            }
            return 0;
        }
    }

    internal enum SpeechChoice { Windows, Whisper, Parakeet }

    // Each context owns an independent top-level window and its own in-memory draft.
    internal sealed partial class Workspace : ApplicationContext
    {
        private readonly Dictionary<int, Writer> open = new Dictionary<int, Writer>();

        internal readonly bool Demonstrating;
        internal SpeechChoice ActiveSpeech { get; private set; }

        internal void SetChoice(SpeechChoice choice)
        {
            if (Program.IsFixture) throw new InvalidOperationException("Fixture selection must not be persisted.");
            CancelPreparation();
            if (choice == SpeechChoice.Parakeet)
            {
                Parakeet.Choose(true);
                LocalModel.Select(false);
            }
            else
            {
                LocalModel.Select(choice == SpeechChoice.Whisper);
                Parakeet.Choose(false);
            }
            if (choice != SpeechChoice.Whisper) LocalModel.Release();
            if (choice != SpeechChoice.Parakeet) Parakeet.Release();
            ActiveSpeech = choice;
            foreach (Writer item in open.Values) item.SpeechChoiceChanged(true);
        }

        internal void SetFixtureChoice(SpeechChoice choice)
        {
            if (!Program.IsFixture) throw new InvalidOperationException("Not in fixture mode.");
            ActiveSpeech = choice;
            foreach (Writer item in open.Values) item.SpeechChoiceChanged(false);
        }

        internal Workspace(bool demonstrating = false)
        {
            Demonstrating = demonstrating;
            if (Program.IsFixture) return;
            if (Parakeet.Supported && Parakeet.Selected && Parakeet.IsInstalled)
                ActiveSpeech = SpeechChoice.Parakeet;
            else if (LocalModel.IsSelected()) ActiveSpeech = SpeechChoice.Whisper;
        }

        internal Writer Open(int kind)
        {
            Writer window;
            if (!open.TryGetValue(kind, out window))
            {
                window = new Writer(this, kind);
                open.Add(kind, window);
                window.FormClosed += delegate
                {
                    open.Remove(kind);
                    if (open.Count == 0) { CloseQuickReview(); CancelPreparation(); ExitThread(); }
                };
                window.Show();
            }
            if (window.WindowState == FormWindowState.Minimized)
                window.WindowState = FormWindowState.Normal;
            window.Activate();
            return window;
        }
    }

    internal static class Native
    {
        [DllImport("user32.dll")] internal static extern IntPtr GetFocus();
        [DllImport("user32.dll")] internal static extern int GetMessageTime();
        [DllImport("user32.dll")] internal static extern IntPtr GetActiveWindow();
        [DllImport("user32.dll")] internal static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll", EntryPoint = "SendMessageW", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern IntPtr SendMessage(IntPtr hwnd, int id, IntPtr option, string text);

        // EM_REPLACESEL, wParam TRUE keeps the native EDIT undo operation.
        internal static void Replace(IntPtr target, string text)
        {
            SendMessage(target, 0x00C2, new IntPtr(1), text);
        }
    }

    // Keep a revision across edit-and-restore and caret-away-and-back changes.
    internal sealed class TargetBox : TextBox
    {
        internal long Revision { get; private set; }
        internal event Action Revised;
        private int start, length;

        private void Change()
        {
            Revision++;
            if (Revised != null) Revised();
        }

        protected override void OnTextChanged(EventArgs args)
        {
            Change();
            base.OnTextChanged(args);
        }

        protected override void OnHandleDestroyed(EventArgs args)
        {
            Change();
            base.OnHandleDestroyed(args);
        }

        protected override void WndProc(ref Message message)
        {
            int id = message.Msg;
            base.WndProc(ref message);
            if (!IsHandleCreated) return;
            if (id == 0x00B1 || id == 0x00C2 || id == 0x0100 || id == 0x0101 ||
                id == 0x0102 || id == 0x0201 || id == 0x0202 || id == 0x0203 ||
                (id == 0x0200 && (message.WParam.ToInt64() & 1) != 0))
            {
                TrackSelection();
            }
        }

        internal void TrackSelection()
        {
            int next = SelectionStart, count = SelectionLength;
            if (start == next && length == count) return;
            start = next;
            length = count;
            Change();
        }

        internal bool Editable
        {
            get
            {
                return IsHandleCreated && !IsDisposed && Visible && Enabled && !ReadOnly &&
                    !UseSystemPasswordChar && PasswordChar == '\0';
            }
        }
    }

    internal sealed class Destination
    {
        internal readonly TargetBox Field;
        internal readonly IntPtr Handle;
        internal readonly string Before;
        internal readonly int Start, Count;
        private readonly long revision;

        internal Destination(TargetBox field)
        {
            field.TrackSelection();
            Field = field;
            Handle = field.Handle;
            Before = field.Text;
            Start = field.SelectionStart;
            Count = field.SelectionLength;
            revision = field.Revision;
        }

        internal bool Matches()
        {
            return Field.Editable && Field.Handle == Handle && Field.Revision == revision &&
                Field.Text == Before && Field.SelectionStart == Start && Field.SelectionLength == Count;
        }

        internal string Proposed(string text)
        {
            return Before.Remove(Start, Count).Insert(Start, text);
        }
    }

    // Mouse commands leave the native insertion caret or the review field focused.
    // Each button has an equivalent keyboard command within this window.
    internal sealed class ActionButton : Button
    {
        internal ActionButton()
        {
            SetStyle(ControlStyles.Selectable, false);
            TabStop = false;
        }
    }

    internal sealed partial class Writer : Form
    {
        internal readonly Panel Surface = new Panel();
        internal readonly TargetBox Heading = new TargetBox();
        internal readonly TargetBox Body = new TargetBox();
        internal readonly TextBox Review = new TextBox();
        internal readonly Label Status;
        internal readonly Label Spot;
        private readonly Button microphone, insert;
        private readonly Timer limit = new Timer();
        private readonly Workspace workspace;
        private readonly int kind;
        private Destination bound;
        private Destination undo;
        private string previous, insertedDraft;
        private bool writing;
        private static readonly string[] Titles = { "Message", "Email", "Notes" };
        private static readonly string[] TopLabels = { "Conversation label", "Subject", "Title" };
        private static readonly string[] BottomLabels = { "Reply", "Email body", "Note" };
        private static readonly Color Paper = Color.FromArgb(248, 249, 253);
        private static readonly Color Ink = Color.FromArgb(35, 39, 58);
        private static readonly Color Muted = Color.FromArgb(83, 91, 119);
        private static readonly Color Accent = Color.FromArgb(68, 87, 196);
        private static readonly Color Pale = Color.FromArgb(230, 234, 251);
        private static readonly Color Warning = Color.FromArgb(149, 59, 21);
        internal bool HasTarget { get { return bound != null; } }
        internal bool Applied { get; private set; }

        internal Writer(Workspace owner, int context)
        {
            workspace = owner;
            kind = context;
            Text = "Prose  /  " + Titles[kind];
            Icon = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            AutoScaleMode = AutoScaleMode.None;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Paper;
            AutoScroll = true;
            Font = Face(15, false);
            ClientSize = new Size(756, 604);
            MinimumSize = new Size(540, 428);
            Surface.Size = ClientSize;
            Surface.BackColor = Paper;
            Controls.Add(Surface);
            ClientSizeChanged += delegate
            {
                Surface.Width = Math.Max(756, ClientSize.Width);
                Surface.Height = Math.Max(604, ClientSize.Height);
            };

            SetUpMark();
            AddLabel("Prose", 71, 13, 148, 43, 28, Ink, true);
            speechLabel = AddLabel(workspace.Demonstrating ? "WINDOWS     /     SYNTHETIC TYPING" : "WINDOWS     /     LOCAL",
                31, 58, 223, 19, 12, Muted, true);
            Command("Speech   F4", 259, 26, 112, OpenSpeechOptions, false).Anchor =
                AnchorStyles.Top | AnchorStyles.Right;
            for (int n = 0; n < Titles.Length; n++)
            {
                int index = n;
                Button tab = Command(Titles[n], 385 + n * 116, 26, 110,
                    delegate { workspace.Open(index); }, n == kind);
                tab.Anchor = AnchorStyles.Top | AnchorStyles.Right;
                tab.AccessibleDescription = "Open " + Titles[n] + " in its own window. Ctrl+" + (n + 1);
            }
            AddLabel(TopLabels[kind], 29, 91, 270, 21, 14, Muted, true);
            AddLabel("Only in this window. Nothing is sent.", 368, 91, 357, 21, 14, Muted, false,
                true).Anchor = AnchorStyles.Top | AnchorStyles.Right;
            Box(Heading, 31, 118, 694, 30, TopLabels[kind], false, 0);
            AddLabel(BottomLabels[kind], 29, 163, 155, 23, 15, Ink, true);
            AddLabel("Place the caret or select words, then press F2.", 227, 163, 498, 23,
                14, Muted, false, true).Anchor = AnchorStyles.Top | AnchorStyles.Right;
            Box(Body, 31, 191, 694, 119, BottomLabels[kind], true, 1);
            Body.Parent.Anchor |= AnchorStyles.Bottom;
            Body.Anchor |= AnchorStyles.Bottom;

            BottomLeft(Command("Set target   F2", 30, 325, 144, Pin, false));
            microphone = BottomLeft(Command("Dictate   F8", 184, 325, 146, SpeechButton, false));
            if (workspace.Demonstrating) microphone.Enabled = false;
            BottomLeft(Command("Undo   Ctrl+Z", 340, 325, 138, UndoInsert, false));
            BottomRight(Command("Copy " + (kind == 2 ? "note" : "body") + "   Ctrl+Shift+C",
                496, 325, 230, delegate { CopyText(Body.Text); }, false));

            BottomLeft(AddLabel("Review", 29, 379, 78, 24, 16, Ink, true));
            int spotLeft = kind == 2 ? 167 : 437;
            Spot = BottomRight(AddLabel("Type, paste or dictate", spotLeft, 379, 725 - spotLeft, 24,
                14, Muted, false, true));
            Box(Review, 31, 410, 694, 77, "Draft for review", true, 2);
            Review.Parent.Anchor = AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;

            insert = BottomLeft(Command("Insert   Ctrl+Enter", 30, 501, 192, Insert, true));
            insert.Enabled = false;
            BottomLeft(Command("Copy draft   Ctrl+Alt+C", 233, 501, 221,
                delegate { CopyText(Review.Text); }, false));
            BottomRight(Command("Release   Esc", 583, 501, 143, Release, false));
            string hint = Program.IsFixture ?
                "Set a target above, then review your draft. Closing this window clears it." :
                "F2 sets a target. F4 sets up Parakeet and the optional Ctrl+Alt+Space shortcut. Closing clears this window.";
            Status = BottomLeft(AddLabel(hint,
                29, 550, 700, 43, 14, Muted, false));
            Status.Anchor |= AnchorStyles.Right;
            Status.AccessibleName = "Insertion status";
            Status.AutoEllipsis = true;
            SetUpStyle();
            Review.TextChanged += delegate { DraftChanged(); };
            Watch(Heading);
            Watch(Body);
            Shown += delegate { Body.Focus(); };
            Deactivate += delegate
            {
                if (Busy) StopSpeech(true);
                InvalidateTarget("Window changed. Set the target again or copy the draft.");
            };
            WireSpeech();
        }

        private void WireSpeech()
        {
#if LOCAL_SPEECH
            limit.Tick += delegate
            {
                if (!finishing) StopSpeech(false);
                else
                {
                    StopSpeech(true);
                    Say("Speech did not finish in time. Your typed draft is unchanged.", true);
                }
            };
#else
            microphone.Enabled = false;
            microphone.Text = "Type only";
            if (!compact) Spot.Text = "Type or paste a draft";
#endif
            FormClosed += delegate { StopSpeech(true); limit.Dispose(); };
            ConfigureSpeech();
        }

        private static Font Face(float pixels, bool bold)
        {
            return new Font("Segoe UI", pixels, bold ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel);
        }

        private static T BottomLeft<T>(T control) where T : Control
        {
            control.Anchor = AnchorStyles.Bottom | AnchorStyles.Left;
            return control;
        }

        private static T BottomRight<T>(T control) where T : Control
        {
            control.Anchor = AnchorStyles.Bottom | AnchorStyles.Right;
            return control;
        }

        private Label AddLabel(string text, int x, int y, int width, int height,
            int size, Color color, bool bold, bool right = false)
        {
            Label label = new Label();
            label.Text = text;
            label.SetBounds(x, y, width, height);
            label.ForeColor = color;
            label.Font = Face(size, bold);
            label.TextAlign = right ? ContentAlignment.MiddleRight : ContentAlignment.MiddleLeft;
            Surface.Controls.Add(label);
            return label;
        }

        private Button Command(string text, int x, int y, int width, Action action, bool primary)
        {
            ActionButton button = new ActionButton();
            button.Text = text;
            button.SetBounds(x, y, width, 38);
            button.FlatStyle = FlatStyle.Flat;
            button.FlatAppearance.BorderSize = 0;
            button.BackColor = primary ? Accent : Pale;
            button.ForeColor = primary ? Color.White : Accent;
            // Windows paints disabled button labels in a system-selected dark tone.
            // Reserve solid indigo for an active action, including during Review.
            button.EnabledChanged += delegate
            {
                button.BackColor = button.Enabled ? (primary ? Accent : Pale) : Color.FromArgb(233, 235, 241);
                button.ForeColor = button.Enabled ? (primary ? Color.White : Accent) : Muted;
                button.FlatAppearance.BorderSize = button.Enabled ? 0 : 1;
                button.FlatAppearance.BorderColor = Color.FromArgb(206, 211, 225);
            };
            button.Font = Face(14, true);
            button.Click += delegate { action(); };
            Surface.Controls.Add(button);
            return button;
        }

        private void Box(TextBox box, int x, int y, int width, int height, string name, bool multi, int order)
        {
            Panel boxPanel = new Panel();
            boxPanel.SetBounds(x - 1, y - 1, width + 2, height + 2);
            boxPanel.TabIndex = order;
            boxPanel.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            boxPanel.BackColor = Color.White;
            boxPanel.Paint += delegate(object sender, PaintEventArgs e)
            {
                Color border = box.Focused ? Accent : Color.FromArgb(201, 207, 229);
                ControlPaint.DrawBorder(e.Graphics, boxPanel.ClientRectangle, border, ButtonBorderStyle.Solid);
            };
            box.GotFocus += delegate { boxPanel.Invalidate(); };
            box.LostFocus += delegate { boxPanel.Invalidate(); };
            box.AccessibleName = name;
            box.BackColor = Color.White;
            box.ForeColor = Ink;
            box.Font = Face(multi ? 18 : 16, false);
            box.BorderStyle = BorderStyle.None;
            box.Multiline = multi;
            box.AcceptsReturn = multi;
            box.HideSelection = false;
            box.MaxLength = multi ? 100000 : 240;
            if (multi) box.ScrollBars = ScrollBars.Vertical;
            box.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            box.SetBounds(12, multi ? 9 : 5, width - 22, height - 15);
            boxPanel.Controls.Add(box);
            Surface.Controls.Add(boxPanel);
        }

        private void Watch(TargetBox field)
        {
            field.Revised += delegate
            {
                if (writing) return;
                if (undo != null && undo.Field == field) ForgetUndo();
                if (bound != null && bound.Field == field)
                    InvalidateTarget("Text or selection changed. Set the target again or copy the draft.");
            };
            field.GotFocus += delegate
            {
                if (bound != null && bound.Field != field)
                    InvalidateTarget("Field changed. Set the target again or copy the draft.");
            };
        }

        // All commands run on this window's UI thread. There is no delayed or global paste.
        internal bool InScope(Control field)
        {
            if (IsDisposed || !IsHandleCreated || !field.IsHandleCreated || field.FindForm() != this ||
                !field.Focused || Native.GetFocus() != field.Handle || Native.GetActiveWindow() != Handle)
                return false;
            IntPtr foreground = Native.GetForegroundWindow();
            // Some window stations have no interactive input desktop. Only the active
            // thread-local child can be edited there, and only through an explicit command.
            return foreground == Handle || (!Environment.UserInteractive && foreground == IntPtr.Zero);
        }

        private void Say(string text, bool warning)
        {
            Status.Text = text;
            Status.ForeColor = warning ? Warning : Muted;
        }

        private void RefreshInsert()
        {
            ink.RefreshState();
            RefreshStyle();
            insert.Enabled = (compact ? origin != null : HasTarget) && !Busy && heldSpeech == null &&
                !String.IsNullOrWhiteSpace(Review.Text);
        }

        private void InvalidateTarget(string reason)
        {
            if (!HasTarget) return;
            draftVersion++;
            bound = null;
            Spot.Text = "No target selected";
            RefreshInsert();
            Say(reason, true);
        }

        private void Release()
        {
            bool canceledStartup = workspace.CancelPreparation();
            StopSpeech(true);
            ForgetHeldSpeech();
            draftVersion++;
            bound = null;
            Spot.Text = "Type, paste or dictate";
            RefreshInsert();
            Say(canceledStartup ? "Startup canceled. F8 will load Parakeet on demand." :
                "Target released. Your writing stays here until you close the window.", false);
        }

        private void Pin()
        {
            Applied = false;
            TargetBox field = Heading.Focused ? Heading : Body;
            if (!InScope(field) || !field.Editable || (field == Heading && kind == 0))
            {
                InvalidateTarget("No writable target selected.");
                Say("Click a writing field above and press F2. Conversation labels are for reference.", true);
                return;
            }
            draftVersion++;
            bound = new Destination(field);
            Spot.Text = field.AccessibleName + (bound.Count == 0 ? "   /   At caret" :
                "   /   Replace selection");
            Say(bound.Count == 0 ? "Check the insertion point. Ctrl+Enter inserts once. Esc releases the target." :
                "Check the words highlighted above. Ctrl+Enter replaces them. Esc releases the target.", false);
            RefreshInsert();
            Review.Focus();
            Review.Select(Review.TextLength, 0);
            MarkReview();
        }

        private void Insert()
        {
            Applied = false;
            Destination target = bound;
            if (heldSpeech != null) { Say(HeldHint,true); return; }
            if (Busy) { Say("Finish dictation and review the transcript before inserting.", true); return; }
            if (target == null)
            {
                Say("No insertion. Select a target with F2 or copy the draft.", true);
                return;
            }
            if ((!InScope(Review) && !InScope(target.Field)) || !target.Matches())
            {
                InvalidateTarget("Target changed. Nothing inserted. Set it again or copy the draft.");
                return;
            }
            string draft = Review.Text;
            StyleDraft approvedPreview = preview;
            if (String.IsNullOrWhiteSpace(draft))
            {
                Say("Type, paste or dictate a draft first.", true);
                return;
            }
            if ((!target.Field.Multiline && draft.IndexOfAny(new char[] { '\r', '\n' }) >= 0) ||
                draft.IndexOf('\0') >= 0 || draft.Length > target.Field.MaxLength - target.Before.Length + target.Count)
            {
                Say("Draft does not fit this field. Shorten it or copy it instead.", true);
                return;
            }
            string expected = target.Proposed(draft);
            if (expected == target.Before)
            {
                Say("The selection already matches the draft. Nothing changed.", false);
                return;
            }
            // Focus can synchronously trigger application events. Check again after it returns.
            if (!target.Field.Focus() || bound != target || !InScope(target.Field) || !target.Matches() ||
                Review.Text != draft || preview != approvedPreview)
            {
                InvalidateTarget("The target or draft changed. Review it and set the target again.");
                return;
            }
            bound = null;
            ForgetUndo();
            writing = true;
            try { Native.Replace(target.Handle, draft); }
            finally { writing = false; }
            RefreshInsert();
            Spot.Text = "Type, paste or dictate";
            if (target.Field.Text != expected || !target.Field.CanUndo)
            {
                Say("Could not verify the edit. Check the field before doing anything else.", true);
                return;
            }
            previous = target.Before;
            insertedDraft = approvedPreview == null ? draft : approvedPreview.Before;
            undo = new Destination(target.Field);
            Applied = true;
            Review.Clear();
            Review.ClearUndo();
            Say("Inserted into " + target.Field.AccessibleName.ToLowerInvariant() +
                ". Ctrl+Z undoes this edit. Nothing was sent.", false);
        }

        private void ForgetUndo()
        {
            undo = null;
            previous = null;
            insertedDraft = null;
        }

        private void UndoInsert()
        {
            Destination change = undo;
            if (change == null || !InScope(change.Field) || !change.Matches() || !change.Field.CanUndo)
            {
                Say("No recent insertion at this caret. Ctrl+Z in a writing field uses its own undo.", true);
                return;
            }
            string expected = previous, recovered = insertedDraft;
            ForgetUndo();
            change.Field.Undo();
            bool restored = change.Field.Text == expected;
            if (restored && Review.TextLength == 0) Review.Text = recovered;
            Say(restored ? "Insertion undone. Original text restored. Your draft is in Review." :
                "Could not verify undo. Check the field.", !restored);
        }

        private bool CopyText(string value)
        {
            if (value.Length == 0) { Say("Nothing to copy yet.", false); return false; }
            try
            {
                Clipboard.SetText(value, TextDataFormat.UnicodeText);
                Say("Copied. Your Windows clipboard history or sync settings may keep a copy.", false);
                return true;
            }
            catch (ExternalException)
            {
                Say("Clipboard busy. Select the text and copy it manually.", true);
                return false;
            }
        }

        // The message queue may deliver an older key after the worker has
        // returned. Confirm only a new press made after the native EDIT was
        // refreshed. The ink animation has no bearing on approval.
        private int? displayedAt;

        private void MarkReview()
        {
            Review.Refresh();
            displayedAt = Environment.TickCount;
        }

        protected override bool ProcessCmdKey(ref Message message, Keys keys)
        {
            return RouteCommand(ref message, keys, Native.GetMessageTime());
        }

        private bool RouteCommand(ref Message message, Keys keys, int postedAt)
        {
            bool confirm = keys == (Keys.Control | Keys.Enter) || (keys == Keys.F9 && heldSpeech != null);
            if ((confirm || keys == Keys.F8 || keys == Keys.F6) &&
                (message.LParam.ToInt64() & (1L << 30)) != 0) return true;
            if (confirm && displayedAt.HasValue && unchecked(postedAt - displayedAt.Value) <= 0) return true;
            if (keys == Keys.F9 && heldSpeech != null) { CopyHeldSpeech(); return true; }
            if (compact) return QuickCommand(keys) || base.ProcessCmdKey(ref message, keys);
            if (keys == (Keys.Control | Keys.D1)) workspace.Open(0);
            else if (keys == (Keys.Control | Keys.D2)) workspace.Open(1);
            else if (keys == (Keys.Control | Keys.D3)) workspace.Open(2);
            else if (keys == Keys.F2) Pin();
            else if (keys == Keys.F4) OpenSpeechOptions();
            else if (keys == Keys.F6) ToggleStyle();
            else if (keys == Keys.F8) { if (!workspace.Demonstrating) ToggleSpeech(); }
            else if (keys == Keys.Escape) Release();
            else if (keys == (Keys.Control | Keys.Enter)) Insert();
            else if (keys == (Keys.Control | Keys.Z) && undo != null && undo.Field.Focused) UndoInsert();
            else if (keys == (Keys.Control | Keys.Shift | Keys.C)) CopyText(Body.Text);
            else if (keys == (Keys.Control | Keys.Alt | Keys.C)) CopyText(Review.Text);
            else return base.ProcessCmdKey(ref message, keys);
            return true;
        }

        internal void AppendRecognized(string words)
        {
            if (String.IsNullOrWhiteSpace(words))
            {
                Say("No words captured. Your draft is unchanged.", true);
                return;
            }
            string prefix = Review.TextLength > 0 && !Char.IsWhiteSpace(Review.Text[Review.TextLength - 1])
                ? " " : "";
            Review.AppendText(prefix + words);
            MarkReview();
            Say(compact ? "Check the words. Ctrl+Enter copies and hides. Paste it yourself in the other app." :
                HasTarget ? "Read it back before you insert. Ctrl+Enter confirms." :
                "Draft ready. Set a target with F2 or copy it.", false);
        }

        internal void TestCommand(Keys keys, bool queued = false, bool repeat = false)
        {
            if (!Program.IsFixture) throw new InvalidOperationException();
            int stamp = queued ? unchecked(displayedAt.Value - 1) : unchecked(Environment.TickCount + 1);
            Message command = Message.Create(Native.GetFocus(), 0x100, new IntPtr((int)(keys & Keys.KeyCode)),
                                             new IntPtr(repeat ? 0x40000001 : 1));
            if (!RouteCommand(ref command, keys, stamp))
                throw new InvalidOperationException("Command did not reach the native window: " + keys);
        }

#if LOCAL_SPEECH
        private SpeechRecognitionEngine engine;
        private volatile int speechLevel;
        private bool finishing;
        internal bool Listening { get { return engine != null; } }
        internal string RecognitionState { get; private set; }

        internal static string SpeechCapability()
        {
            try
            {
                int count = SpeechRecognitionEngine.InstalledRecognizers().Count;
                return "Windows speech runtime, " + count + " installed recognizer(s). No microphone test.";
            }
            catch (Exception) { return "Speech enumeration unavailable. No microphone test."; }
        }

        internal static RecognizerInfo SelectRecognizer()
        {
            RecognizerInfo selected = null;
            foreach (RecognizerInfo item in SpeechRecognitionEngine.InstalledRecognizers())
            {
                if (selected == null) selected = item;
                if (item.Culture.Equals(System.Globalization.CultureInfo.CurrentUICulture))
                    return item;
            }
            return selected;
        }

        // The live and synthetic paths differ only in the input binding.
        private void BeginTake(RecognizerInfo selected, Action<SpeechRecognitionEngine> bindInput)
        {
            versionAtStart = draftVersion;
            engine = new SpeechRecognitionEngine(selected);
            engine.LoadGrammar(new DictationGrammar());
            bindInput(engine);
            speechLevel = 0;
            engine.AudioLevelUpdated += delegate(object source, AudioLevelUpdatedEventArgs update)
            {
                if (source == engine) speechLevel = update.AudioLevel;
            };
            engine.RecognizeCompleted += SpeechFinished;
            RecognitionState = "listening";
            engine.RecognizeAsync(RecognizeMode.Single);
            microphone.Text = "Stop   F8";
            finishing = false;
            limit.Interval = 45000;
            limit.Start();
            RefreshInsert();
        }

        internal void RecognizeFixture(RecognizerInfo selected, System.IO.MemoryStream wave)
        {
            if (Listening || wave == null || wave.Length < 44 || !InScope(Review))
                throw new InvalidOperationException("Expected an active synthetic fixture with a WAV stream.");
            BeginTake(selected, delegate(SpeechRecognitionEngine instance)
            {
                instance.SetInputToWaveStream(wave);
            });
        }

        private void ToggleWindowsSpeech()
        {
            if (Listening) { StopSpeech(false); return; }
            if (Body.Focused || Heading.Focused) Pin();
            if (!InScope(Review))
            {
                Say("Focus the review box or set a target with F2 before dictating.", true);
                return;
            }
            try
            {
                RecognizerInfo selected = SelectRecognizer();
                if (selected == null)
                {
                    Say("No Windows speech pack. Press F4 for Whisper or type in Review.", true);
                    return;
                }
                BeginTake(selected, delegate(SpeechRecognitionEngine instance)
                {
                    instance.SetInputToDefaultAudioDevice();
                });
                Say("Listening in " + selected.Culture.DisplayName +
                    ". Pause or press F8 to finish. Esc cancels.", false);
            }
            catch (Exception)
            {
                StopSpeech(true);
                Say("Cannot use local speech. Check the microphone and Windows speech pack, or type below.", true);
            }
        }

        private void SpeechFinished(object sender, RecognizeCompletedEventArgs result)
        {
            try
            {
                BeginInvoke((Action)delegate
                {
                    if (sender != engine) return;
                    string words = result.Error == null && !result.Cancelled && result.Result != null ?
                        result.Result.Text : null;
                    RecognitionState = result.Error != null ? result.Error.GetType().Name :
                        result.Cancelled ? "cancelled" : String.IsNullOrWhiteSpace(words) ? "no-words" : "recognized";
                    StopSpeech(true);
                    DeliverSpeech(words);
                });
            }
            catch (InvalidOperationException) { /* Window closed during recognition. */ }
        }

        private void StopWindowsSpeech(bool cancel)
        {
            if (!Listening || (finishing && !cancel)) return;
            limit.Stop();
            if (!cancel)
            {
                try
                {
                    finishing = true;
                    engine.RecognizeAsyncStop();
                    limit.Interval = 5000;
                    limit.Start();
                    Say("Finishing dictation. Esc cancels.", false);
                    return;
                }
                catch (InvalidOperationException) { /* Already finished. */ }
            }
            SpeechRecognitionEngine old = engine;
            engine = null;
            finishing = false;
            old.RecognizeCompleted -= SpeechFinished;
            try { old.RecognizeAsyncCancel(); }
            catch (InvalidOperationException) { }
            old.Dispose();
            microphone.Text = "Dictate   F8";
            RefreshInsert();
        }
#else
        private bool Listening { get { return false; } }
        internal static string SpeechCapability() { return "Typed input build. No speech runtime found."; }
        private void ToggleWindowsSpeech()
        {
            microphone.Text = "Type only";
            Say("This build has no desktop speech runtime. Type or paste a draft below.", true);
        }
        private void StopWindowsSpeech(bool cancel) { }
#endif
    }
}
