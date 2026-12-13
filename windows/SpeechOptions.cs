using System;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace ProseWindows
{
    internal sealed partial class Workspace
    {
        private CancellationTokenSource preparation;

        internal bool CancelPreparation()
        {
            CancellationTokenSource pending = preparation;
            if (pending == null) return false;
            preparation = null;
            pending.Cancel();
            return true;
        }

        // Startup never installs, repairs, contacts a download host or opens an audio device.
        internal async void PrepareSelectedSpeech(Writer initial, bool announce = true)
        {
            if (preparation != null || ActiveSpeech != SpeechChoice.Parakeet || initial.IsDisposed) return;
            // Only a chosen, installed model can be preloaded. Opening a take
            // never repairs or downloads weights. Fixtures use a separate path.
            if (Program.IsFixture ? !StartupCheck.Enabled || StartupCheck.Serial : !Parakeet.Selected) return;
            using (CancellationTokenSource pending = new CancellationTokenSource(45000))
            {
                preparation = pending;
                const string loading = "Loading Parakeet on this PC. F8 can start a take now. Esc cancels startup.";
                if (announce) initial.Status.Text = loading;
                bool ready = false;
                try
                {
                    await Task.Run(() => Parakeet.Prepare(pending.Token));
                    ready = !pending.IsCancellationRequested;
                }
                catch (Exception) { /* Typing remains available after a canceled or failed load. */ }
                finally
                {
                    if (preparation == pending)
                    {
                        preparation = null;
                        if (ready)
                        {
                            foreach (Writer item in open.Values) item.ModelReady();
                            if (quick != null) quick.ModelReady();
                        }
                        if (announce && !initial.IsDisposed && initial.Status.Text == loading)
                            initial.Status.Text = ready ? "Parakeet is ready. F8 starts and stops dictation." :
                                "Could not preload Parakeet. Press F4 to check its files or choose another engine.";
                    }
                }
            }
        }
    }

    internal sealed class SpeechOptions : Form
    {
        private readonly Workspace workspace;
        private readonly Button desktop, whisper, parakeet, close, shortcut;
        private readonly Label status;
        private readonly ProgressBar progress;
        private CancellationTokenSource download;
        private static readonly Color Indigo = Color.FromArgb(68, 87, 196);
        private static readonly Color Muted = Color.FromArgb(83, 91, 119);
        internal readonly Panel Surface = new Panel();

        internal SpeechOptions(Workspace owner, bool welcome = false)
        {
            workspace = owner;
            Text = welcome ? "Welcome to Prose" : "Prose  /  Speech and shortcut";
            ShowIcon = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MinimizeBox = MaximizeBox = false;
            ShowInTaskbar = false;
            AutoScaleMode = AutoScaleMode.None;
            StartPosition = FormStartPosition.CenterParent;
            ClientSize = new Size(598, 634);
            Surface.Dock = DockStyle.Fill;
            Surface.BackColor = Color.FromArgb(248, 249, 253);
            Controls.Add(Surface);
            LabelAt(welcome ? "Welcome to Prose" : "Speech and shortcut", 28, 19, 544, 38, 25, true);
            LabelAt(welcome ? "Dictate with F8. Review your words. Ctrl+Enter inserts them." :
                "Choose one engine for all three windows. F8 starts a take.", 29, 59, 542, 31, 15, false);

            LabelAt("Parakeet · recommended", 29, 103, 336, 27, 17, true);
            LabelAt("671 MB download for x64 Windows. Press F8 again to finish. Stays ready until you switch engines or quit.",
                29, 134, 337, 61, 14, false);
            bool haveParakeet = !Program.IsFixture && Parakeet.IsInstalled;
            parakeet = Option(haveParakeet ? "Verify and use" : "Download and use", 385, 120, 184, true,
                delegate { Install(SpeechChoice.Parakeet); });
            parakeet.Enabled = Parakeet.Supported;
            if (!parakeet.Enabled) parakeet.Text = "Unavailable";

            LabelAt("Whisper Small · English", 29, 204, 336, 27, 17, true);
            LabelAt("198 MB download for x64 Windows. Press F8 again to finish. Loads the model for each take.",
                29, 235, 337, 61, 14, false);
            bool haveWhisper = !Program.IsFixture && LocalModel.HasFiles(LocalModel.Folder);
            whisper = Option(haveWhisper ? "Verify and use" : "Download and use", 385, 221, 184, false,
                delegate { Install(SpeechChoice.Whisper); });
            whisper.Enabled = LocalModel.Supported;
            if (!whisper.Enabled) whisper.Text = "Unavailable";

            LabelAt("Windows speech", 29, 303, 336, 27, 17, true);
#if LOCAL_SPEECH
            LabelAt("Uses an installed speech pack. Pause to finish a phrase. No additional download from Prose.",
                29, 334, 337, 56, 14, false);
            desktop = Option(workspace.ActiveSpeech == SpeechChoice.Windows ? "Selected" : "Use Windows",
                385, 320, 184, false, ChooseDesktop);
#else
            LabelAt("This build has no Windows speech runtime. You can still type and paste in Review.",
                29, 334, 337, 56, 14, false);
            desktop = Option("Use typing only", 385, 320, 184, false, ChooseDesktop);
#endif
            desktop.Enabled = workspace.ActiveSpeech != SpeechChoice.Windows;
            LabelAt("Quick Review  ·  Ctrl+Alt+Space", 29, 395, 353, 27, 17, true);
            LabelAt("Open from another app while Prose is running. Copy after review and paste yourself.",
                29, 425, 344, 58, 14, false);
            shortcut = Option(workspace.QuickEnabled ? "Turn shortcut off" : "Enable this session",
                385, 409, 184, false, ToggleShortcut);
            LabelAt("Setup checks files from Hugging Face and GitHub. Your audio stays on this PC. The microphone stays off during setup.",
                29, 488, 539, 52, 14, false);
            progress = new ProgressBar();
            progress.SetBounds(31, 541, 535, 7);
            progress.Style = ProgressBarStyle.Marquee;
            progress.Visible = false;
            Surface.Controls.Add(progress);
            string current = workspace.ActiveSpeech == SpeechChoice.Parakeet ? "Parakeet" :
                workspace.ActiveSpeech == SpeechChoice.Whisper ? "Whisper" : "Windows mode";
            status = LabelAt(Parakeet.Supported ? current + " is selected." :
                "Parakeet needs the packaged x64 decoder folder.", 29, 562, 386, 65, 14, false);
            if (welcome && Parakeet.Supported)
                status.Text = "No account needed. You can type now and return to speech setup with F4.";
            close = Option(welcome ? "Start typing" : "Close", 438, 567, 130, false, Close);
            Shown += delegate { close.Focus(); };
            FormClosing += delegate(object sender, FormClosingEventArgs e)
            {
                if (download == null) return;
                e.Cancel = true;
                status.Text = "Canceling download…";
                download.Cancel();
            };
        }

        private Label LabelAt(string text, int x, int y, int width, int height, int size, bool bold)
        {
            Label item = new Label();
            item.Text = text;
            item.SetBounds(x, y, width, height);
            item.Font = new Font("Segoe UI", size, bold ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel);
            item.ForeColor = bold ? Color.FromArgb(35, 39, 58) : Muted;
            Surface.Controls.Add(item);
            return item;
        }

        private Button Option(string title, int x, int y, int width, bool primary, Action action)
        {
            Button button = new Button();
            button.Text = title;
            button.Font = new Font("Segoe UI", 14, FontStyle.Bold, GraphicsUnit.Pixel);
            button.SetBounds(x, y, width, 40);
            button.FlatStyle = FlatStyle.Flat;
            button.FlatAppearance.BorderSize = 0;
            button.BackColor = primary ? Indigo : Color.FromArgb(230, 234, 251);
            button.ForeColor = primary ? Color.White : Indigo;
            button.EnabledChanged += delegate
            {
                button.BackColor = primary && button.Enabled ? Indigo : Color.FromArgb(230, 234, 251);
            };
            button.Click += delegate { action(); };
            Surface.Controls.Add(button);
            return button;
        }

        private void ToggleShortcut()
        {
            if (download != null || Program.IsFixture) return;
            bool enable = !workspace.QuickEnabled;
            if (!workspace.SetQuickEnabled(enable))
            {
                status.Text = enable ?
                    "Ctrl+Alt+Space is unavailable. Another app may be using it. The shortcut is off." :
                    "Could not release the shortcut. Close all Prose windows to release it.";
                return;
            }
            shortcut.Text = enable ? "Turn shortcut off" : "Enable this session";
            status.Text = enable ? "Shortcut on. Close settings, switch to another app and press Ctrl+Alt+Space." :
                "Shortcut off. Any Quick Review draft stays in memory until you quit Prose.";
        }

        private void ChooseDesktop()
        {
            if (Program.IsFixture) return;
            try
            {
                workspace.SetChoice(SpeechChoice.Windows);
                Close();
            }
            catch (Exception) { status.Text = "Could not save your selection. Check local folder access."; }
        }

        private async void Install(SpeechChoice choice)
        {
            bool useParakeet = choice == SpeechChoice.Parakeet;
            if (Program.IsFixture || download != null ||
                !(useParakeet ? Parakeet.Supported : LocalModel.Supported)) return;
            desktop.Enabled = whisper.Enabled = parakeet.Enabled = shortcut.Enabled = false;
            close.Text = "Cancel";
            progress.Visible = true;
            bool ready = false;
            // A 652 MB encoder alone takes almost nine minutes at 10 Mbps.
            // Fetch already bounds each connect/read to 25 seconds, validates
            // byte counts and digests, and observes Cancel. The worker has
            // a separate 45-second handshake deadline after the transfer.
            using (CancellationTokenSource operation = new CancellationTokenSource())
            {
                download = operation;
                IProgress<string> updates = new Progress<string>(delegate(string note)
                {
                    if (download == operation && !operation.IsCancellationRequested) status.Text = note;
                });
                try
                {
                    await Task.Run(delegate
                    {
                        if (useParakeet) Parakeet.EnsureInstalled(updates.Report, operation.Token);
                        else LocalModel.EnsureInstalled(LocalModel.Folder, updates.Report, operation.Token);
                    });
                    operation.Token.ThrowIfCancellationRequested();
                    workspace.SetChoice(choice);
                    ready = true;
                }
                catch (Exception error)
                {
                    status.Text = operation.IsCancellationRequested ? "Setup stopped. Your current choice is unchanged." :
                        error is InvalidDataException ? "Verification failed. The file was rejected." :
                        "Setup failed. Check your connection and free space, then try again.";
                }
                finally
                {
                    if (!ready && useParakeet && workspace.ActiveSpeech != SpeechChoice.Parakeet)
                        Parakeet.Release();
                    download = null;
                    desktop.Enabled = workspace.ActiveSpeech != SpeechChoice.Windows;
                    parakeet.Enabled = Parakeet.Supported;
                    whisper.Enabled = LocalModel.Supported;
                    shortcut.Enabled = true;
                    progress.Visible = false;
                    close.Text = "Close";
                }
            }
            if (ready) Close();
        }

        protected override bool ProcessCmdKey(ref Message message, Keys keys)
        {
            if (keys != Keys.Escape) return base.ProcessCmdKey(ref message, keys);
            Close();
            return true;
        }
    }

    internal sealed partial class Writer
    {
        internal void Welcome()
        {
            if (Program.IsFixture || IsDisposed) return;
            // Only a local first-launch marker. No settings, words, shortcut
            // or model download is implied by closing this window.
            string home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "Prose", "Windows");
            string marker = Path.Combine(home, "welcome-06");
            if (workspace.ActiveSpeech == SpeechChoice.Windows && !File.Exists(marker))
            {
                workspace.SettingsVisible = true;
                try
                {
                    using (SpeechOptions options = new SpeechOptions(workspace,true)) options.ShowDialog(this);
                }
                finally { workspace.SettingsVisible = false; }
                if (IsDisposed) return;
                try
                {
                    Directory.CreateDirectory(home);
                    using (File.Open(marker, FileMode.CreateNew, FileAccess.Write)) { }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                Body.Focus();
                return;
            }
            workspace.PrepareSelectedSpeech(this);
        }

        private Label speechLabel;
        private readonly System.Windows.Forms.Timer captureLimit = new System.Windows.Forms.Timer { Interval = 45000 };
        private IVoiceTake capture;
        private CancellationTokenSource decoding;
        private bool Busy { get { return Listening || capture != null || decoding != null; } }

        // All reads and writes below happen on the Writer UI thread. A new
        // binding or even an edit that is undone invalidates the old take.
        private long draftVersion, versionAtStart;
        private string heldSpeech;
        private const string HeldHint = "Draft or target changed. F9 copies speech only. Esc discards it. Clipboard history may keep a copy.";

        private void SpeechButton()
        {
            if (heldSpeech == null) ToggleSpeech();
            else CopyHeldSpeech();
        }

        private void DeliverSpeech(string words)
        {
            if (String.IsNullOrWhiteSpace(words))
            {
                Say("No words captured. Your draft is unchanged.", true);
                return;
            }
            if (versionAtStart != draftVersion || !InScope(Review) ||
                Review.ReadOnly || Review.UseSystemPasswordChar || Review.PasswordChar != '\0' ||
                (bound != null && !bound.Matches()) || (compact && origin == null) ||
                words.Length + Review.TextLength + 1 > Review.MaxLength)
            {
                heldSpeech = words;
                microphone.Text = "Copy take   F9";
                Say(HeldHint,true);
                RefreshInsert();
                MarkReview();
                return;
            }
            AppendRecognized(words);
        }

        private void ForgetHeldSpeech()
        {
            if (heldSpeech == null) return;
            heldSpeech = null;
            microphone.Text = "Dictate   F8";
            RefreshInsert();
        }

        private void CopyHeldSpeech()
        {
            if (Busy || heldSpeech == null || !Visible || Native.GetActiveWindow() != Handle) return;
            string take = heldSpeech;
            if (Program.IsFixture)
            {
                if (!StartupCheck.Enabled) return;
                StartupCheck.Copied = take;
            }
            else if (!CopyText(take)) return;
            if (IsDisposed || !Object.ReferenceEquals(take,heldSpeech)) return;
            ForgetHeldSpeech();
            Say("Speech copied. Your draft is unchanged. Use Ctrl+V where you want the words.",false);
        }

        private void ConfigureSpeech()
        {
            Review.TextChanged += delegate { draftVersion++; };
            Review.HandleDestroyed += delegate { draftVersion++; };
            captureLimit.Tick += delegate { EndLocalRecording(); };
            FormClosed += delegate { captureLimit.Dispose(); };
            SpeechChoiceChanged(false);
        }

        internal void ModelReady()
        {
            if (!IsDisposed && capture != null && workspace.ActiveSpeech == SpeechChoice.Parakeet &&
                Status.Text == RecordingHint)
                Say("Recording locally. Parakeet is ready. F8 finishes the take. Esc cancels.",false);
        }

        private const string RecordingHint = "Recording locally for up to 45 seconds. F8 finishes the take. Esc cancels.";

        internal void SpeechChoiceChanged(bool announce)
        {
            if (workspace.Demonstrating) return;
            speechLabel.Text = workspace.ActiveSpeech == SpeechChoice.Parakeet ? "WINDOWS     /     PARAKEET" :
                workspace.ActiveSpeech == SpeechChoice.Whisper ? "WINDOWS     /     WHISPER SMALL.EN" :
                "WINDOWS     /     LOCAL";
#if LOCAL_SPEECH
            microphone.Enabled = true;
#else
            microphone.Enabled = workspace.ActiveSpeech != SpeechChoice.Windows;
#endif
            microphone.Text = microphone.Enabled ? "Dictate   F8" : "Type only";
            if (announce)
                Say(workspace.ActiveSpeech == SpeechChoice.Windows ?
                    "Windows mode selected. You can type a draft at any time." :
                    workspace.ActiveSpeech + " is ready. Press F8 to start and again to finish.", false);
        }

        private void OpenSpeechOptions()
        {
            if (Program.IsFixture && !StartupCheck.Enabled) return;
            if (heldSpeech != null) { Say(HeldHint,true); return; }
            if (Busy) { Say("Finish this take first, or press Esc to cancel.", true); return; }
            // Looking at settings or turning on Quick Review should not throw
            // away an in-flight load. SetChoice, Escape and quit still cancel it.
            workspace.SettingsVisible = true;
            try
            {
                using (SpeechOptions options = new SpeechOptions(workspace))
                {
                    if (Program.IsFixture) options.Shown += delegate { options.BeginInvoke((Action)options.Close); };
                    options.ShowDialog(this);
                }
            }
            finally { workspace.SettingsVisible = false; }
        }

        private void ToggleSpeech()
        {
            if (heldSpeech != null) { Say(HeldHint,true); return; }
            // The scripted actor can feed known PCM to the in-memory Take only.
            if (Program.IsFixture && ((!StartupCheck.Enabled && !workspace.Demonstrating) ||
                workspace.ActiveSpeech != SpeechChoice.Parakeet)) return;
            if (workspace.ActiveSpeech == SpeechChoice.Windows) { ToggleWindowsSpeech(); return; }
            if (capture != null) { EndLocalRecording(); return; }
            if (decoding != null) { Say("Transcribing on this PC. Esc cancels.", false); return; }
            bool installed = workspace.ActiveSpeech == SpeechChoice.Parakeet ?
                Parakeet.IsInstalled : LocalModel.HasFiles(LocalModel.Folder);
            if (!installed)
            {
                Say("Speech files are missing. Press F4 to repair setup or choose another engine.", true);
                return;
            }
            if (Body.Focused || Heading.Focused) Pin();
            if (!InScope(Review)) { Say("Choose a writing field first or click inside Review.", true); return; }
            try
            {
                versionAtStart = draftVersion;
                capture = Program.IsFixture ? (IVoiceTake)new WaveCapture.Take() : new WaveCapture();
                microphone.Text = "Stop   F8";
                captureLimit.Start();
                RefreshInsert();
                Say(RecordingHint, false);
                // Start capture first, then overlap any missing model startup
                // with the take, including the first one after an explicit Esc.
                workspace.PrepareSelectedSpeech(this, false);
            }
            catch (Exception)
            {
                StopSpeech(true);
                Say("Cannot open the microphone. Check Windows permissions or type a draft.", true);
            }
        }

        private void StopSpeech(bool cancel)
        {
            if (capture == null && decoding == null) { StopWindowsSpeech(cancel); return; }
            if (!cancel) { EndLocalRecording(); return; }
            captureLimit.Stop();
            if (capture != null) { capture.Dispose(); capture = null; }
            if (decoding != null)
            {
                CancellationTokenSource old = decoding;
                decoding = null;
                old.Cancel();
            }
            microphone.Text = "Dictate   F8";
            RefreshInsert();
            Say("Take canceled. Your draft is unchanged.", false);
        }

        // Both the user-facing take and the fixed benchmark use this dispatch.
        internal string DecodeRecording(byte[] wave, CancellationToken stop, string folder, DecoderStats stats)
        {
            SpeechChoice choice = workspace.ActiveSpeech;
            if (choice == SpeechChoice.Parakeet) return Parakeet.Decode(wave, stop);
            if (choice == SpeechChoice.Whisper)
                return LocalModel.Decode(folder ?? LocalModel.Folder, wave, stop, stats);
            throw new InvalidOperationException("Expected a local model.");
        }

        private async void EndLocalRecording()
        {
            if (capture == null) return;
            captureLimit.Stop();
            byte[] wave;
            IVoiceTake microphoneTake = capture;
            capture = null;
            microphone.Text = "Dictate   F8";
            try
            {
                using (microphoneTake) wave = microphoneTake.End();
            }
            catch (Exception)
            {
                Say("Recording was too short, quiet or incomplete. Try again or type a draft.", true);
                RefreshInsert();
                return;
            }
            using (CancellationTokenSource operation = new CancellationTokenSource(65000))
            {
                decoding = operation;
                RefreshInsert();
                Say("Transcribing with " + workspace.ActiveSpeech + " on this PC. Esc cancels.", false);
                try
                {
                    string words = await Task.Run(delegate
                    {
                        try { return DecodeRecording(wave, operation.Token, null, null); }
                        finally { Array.Clear(wave, 0, wave.Length); }
                    });
                    if (decoding == operation && !IsDisposed && !operation.IsCancellationRequested)
                        DeliverSpeech(words);
                }
                catch (Exception error)
                {
                    if (decoding == operation && !IsDisposed)
                        Say(error is InvalidDataException ? "Speech verification failed. Press F4 to repair the files." :
                            "Could not finish locally. Press F4 to choose another engine or type a draft.", true);
                }
                finally
                {
                    if (decoding == operation && !IsDisposed)
                    {
                        decoding = null;
                        RefreshInsert();
                    }
                }
            }
        }
    }
}
