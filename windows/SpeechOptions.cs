using System;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace ProseWindows
{
    internal sealed class SpeechOptions : Form
    {
        private readonly Workspace workspace;
        private readonly Button desktop, whisper, close;
        private readonly Label status;
        private readonly ProgressBar progress;
        private CancellationTokenSource download;
        private static readonly Color Indigo = Color.FromArgb(68, 87, 196);
        private static readonly Color Muted = Color.FromArgb(83, 91, 119);
        internal readonly Panel Surface = new Panel();

        internal SpeechOptions(Workspace owner)
        {
            workspace = owner;
            Text = "Prose  /  Local speech";
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MinimizeBox = MaximizeBox = false;
            ShowInTaskbar = false;
            AutoScaleMode = AutoScaleMode.None;
            StartPosition = FormStartPosition.CenterParent;
            ClientSize = new Size(586, 446);
            Surface.Dock = DockStyle.Fill;
            Surface.BackColor = Color.FromArgb(248, 249, 253);
            Controls.Add(Surface);
            LabelAt("Local speech", 28, 19, 528, 38, 25, true);
            LabelAt("F8 starts a take. You review every transcript before inserting.", 29, 59, 532, 34, 15, false);
            LabelAt("Windows speech", 29, 105, 330, 26, 17, true);
            LabelAt("Uses an installed speech pack. Pause to finish a phrase.", 29, 134, 326, 50, 14, false);
            desktop = Option(workspace.UseWhisper ? "Use Windows" : "Selected", 372, 113, 184, false, ChooseDesktop);
            desktop.Enabled = workspace.UseWhisper;
#if !LOCAL_SPEECH
            desktop.Text = workspace.UseWhisper ? "Use typing only" : "Typing only";
#endif
            LabelAt("Whisper Small  ·  English", 29, 193, 335, 29, 17, true);
            LabelAt("Press F8 again to finish. Uses your CPU on x64 Windows. No account or key.", 29, 226, 327, 55, 14, false);
            bool installed = !Program.IsFixture && LocalModel.HasFiles(LocalModel.Folder);
            whisper = Option(installed ? "Verify and use" : "Download and use", 372, 207, 184, true, Install);
            whisper.Enabled = LocalModel.Supported;
            LabelAt("Setup downloads up to 198 MB from GitHub and Hugging Face and checks both files. Your audio stays on this PC.",
                29, 283, 530, 57, 14, false);
            progress = new ProgressBar();
            progress.SetBounds(31, 345, 523, 7);
            progress.Style = ProgressBarStyle.Marquee;
            progress.Visible = false;
            Surface.Controls.Add(progress);
            status = LabelAt(LocalModel.Supported ? "No microphone access during setup." :
                "Whisper requires x64 Windows.", 29, 365, 376, 63, 14, false);
            close = Option("Close", 426, 375, 130, false, Close);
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

        private void ChooseDesktop()
        {
            if (Program.IsFixture) return;
            try
            {
                workspace.SetChoice(false);
                Close();
            }
            catch (Exception) { status.Text = "Could not save your selection. Check local folder access."; }
        }

        private async void Install()
        {
            if (Program.IsFixture || download != null || !LocalModel.Supported) return;
            desktop.Enabled = whisper.Enabled = false;
            close.Text = "Cancel";
            progress.Visible = true;
            bool ready = false;
            using (CancellationTokenSource operation = new CancellationTokenSource(180000))
            {
                download = operation;
                IProgress<string> updates = new Progress<string>(delegate(string note)
                {
                    if (download == operation && !operation.IsCancellationRequested) status.Text = note;
                });
                try
                {
                    await Task.Run(() => LocalModel.EnsureInstalled(LocalModel.Folder, updates.Report, operation.Token));
                    operation.Token.ThrowIfCancellationRequested();
                    workspace.SetChoice(true);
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
                    download = null;
                    desktop.Enabled = workspace.UseWhisper;
                    whisper.Enabled = LocalModel.Supported;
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
        private Label speechLabel;
        private readonly System.Windows.Forms.Timer captureLimit = new System.Windows.Forms.Timer { Interval = 45000 };
        private WaveCapture capture;
        private CancellationTokenSource decoding;
        private bool Busy { get { return Listening || capture != null || decoding != null; } }

        private void ConfigureSpeech()
        {
            captureLimit.Tick += delegate { EndWhisper(); };
            FormClosed += delegate { captureLimit.Dispose(); };
            SpeechChoiceChanged(false);
        }

        internal void SpeechChoiceChanged(bool announce)
        {
            if (workspace.Demonstrating) return;
            speechLabel.Text = workspace.UseWhisper ? "WINDOWS     /     WHISPER SMALL.EN" : "WINDOWS     /     LOCAL";
#if LOCAL_SPEECH
            microphone.Enabled = true;
#else
            microphone.Enabled = workspace.UseWhisper;
#endif
            microphone.Text = microphone.Enabled ? "Dictate   F8" : "Type only";
            if (announce)
                Say(workspace.UseWhisper ? "Whisper is ready. Press F8 to start and again to finish." :
                    "Windows mode selected. You can type a draft at any time.", false);
        }

        private void OpenSpeechOptions()
        {
            if (Program.IsFixture) return;
            if (Busy) { Say("Finish this take first, or press Esc to cancel.", true); return; }
            using (SpeechOptions options = new SpeechOptions(workspace)) options.ShowDialog(this);
        }

        private void ToggleSpeech()
        {
            if (Program.IsFixture) return;
            if (!workspace.UseWhisper) { ToggleWindowsSpeech(); return; }
            if (capture != null) { EndWhisper(); return; }
            if (decoding != null) { Say("Transcribing on this PC. Esc cancels.", false); return; }
            if (!LocalModel.HasFiles(LocalModel.Folder))
            {
                Say("Whisper files are missing. Press F4 to repair setup or use Windows speech.", true);
                return;
            }
            if (Body.Focused || Heading.Focused) Pin();
            if (!InScope(Review)) { Say("Choose a writing field first or click inside Review.", true); return; }
            try
            {
                capture = new WaveCapture();
                microphone.Text = "Stop   F8";
                captureLimit.Start();
                RefreshInsert();
                Say("Recording locally for up to 45 seconds. F8 finishes the take. Esc cancels.", false);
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
            if (!cancel) { EndWhisper(); return; }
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

        private async void EndWhisper()
        {
            if (capture == null) return;
            captureLimit.Stop();
            byte[] wave;
            WaveCapture microphoneTake = capture;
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
                Say("Transcribing with Whisper on this PC. Esc cancels.", false);
                try
                {
                    string words = await Task.Run(delegate
                    {
                        try { return LocalModel.Decode(LocalModel.Folder, wave, operation.Token); }
                        finally { Array.Clear(wave, 0, wave.Length); }
                    });
                    if (decoding == operation && !IsDisposed && !operation.IsCancellationRequested)
                        AppendRecognized(words);
                }
                catch (Exception error)
                {
                    if (decoding == operation && !IsDisposed)
                        Say(error is InvalidDataException ? "Whisper verification failed. Press F4 to repair the files." :
                            "Could not finish locally. Press F4 to choose Windows speech or type a draft.", true);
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
