using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace ProseWindows
{
    internal sealed partial class Writer
    {
        private InkMark ink;

        private void SetUpMark()
        {
            ink = new InkMark(this);
            ink.SetBounds(31, 18, 34, 35);
            Surface.Controls.Add(ink);
        }

        // A scripted run supplies its actual PCM instead of opening a device.
        internal void DemoMark(byte[] wav, bool transcribing)
        {
            if (!Program.IsFixture || !workspace.Demonstrating)
                throw new InvalidOperationException("Expected a scripted speech fixture.");
            ink.Fixture(wav, transcribing);
        }

        internal static double Envelope(byte[] samples, int first, int end)
        {
            if (samples == null || first < 0 || first >= end || end > samples.Length) return 0;
            int start = Math.Max(first, end - 1600);
            double sum = 0;
            for (int n = start; n + 1 < end; n += 2)
            {
                double sample = BitConverter.ToInt16(samples, n) / 32768.0;
                sum += sample * sample;
            }
            return Math.Min(1.0, Math.Sqrt(sum * 2 / (end - start)) * 8.5);
        }

        private sealed class InkMark : Control
        {
            private readonly Writer owner;
            private readonly Timer pulse = new Timer { Interval = 16 };
            private readonly Stopwatch clock = new Stopwatch();
            private byte[] source;
            private bool processing;
            private double strength;
            private double phase;
            private bool reviewing;

            internal InkMark(Writer form)
            {
                owner = form;
                DoubleBuffered = true;
                TabStop = false;
                BackColor = Paper;
                AccessibleRole = AccessibleRole.Graphic;
                AccessibleName = "Prose";
                pulse.Tick += delegate { Tick(); };
            }

            internal void Fixture(byte[] wav, bool writing)
            {
                source = wav;
                processing = writing;
                clock.Restart();
                RefreshState();
            }

            internal void ReviewChange()
            {
                if (IsDisposed || owner.Busy || !Visible) return;
                if (!(Program.IsFixture && owner.workspace.Demonstrating) &&
                    (!SystemInformation.IsMenuAnimationEnabled || SystemInformation.HighContrast)) return;
                reviewing = true;
                phase = 0;
                clock.Restart();
                RefreshState();
            }

            internal void RefreshState()
            {
                if (IsDisposed) return;
                if (owner.Busy || !owner.StyleActive || source != null || processing) reviewing = false;
                bool running = source != null || processing || owner.Busy || reviewing;
                if (running && !clock.IsRunning) clock.Restart();
                if (!running)
                {
                    pulse.Stop();
                    clock.Reset();
                    phase = strength = 0;
                }
                else if ((Program.IsFixture && owner.workspace.Demonstrating) ||
                         (SystemInformation.IsMenuAnimationEnabled && !SystemInformation.HighContrast))
                    pulse.Start();
                Invalidate();
            }

            private void Tick()
            {
                if (reviewing && (clock.ElapsedMilliseconds >= 480 || !owner.StyleActive))
                {
                    reviewing = false;
                    RefreshState();
                    return;
                }
                if ((owner.WindowState == FormWindowState.Minimized || !Visible)) return;
                if (source == null && !processing && !owner.Busy && !reviewing) { RefreshState(); return; }
                phase = clock.Elapsed.TotalSeconds;
                double current = 0;
                if (source != null)
                    current = Envelope(source, 44, Math.Min(source.Length, 44 + 32 * (int)clock.ElapsedMilliseconds));
                else if (owner.capture != null)
                    current = owner.capture.Level;
#if LOCAL_SPEECH
                else if (owner.engine != null)
                    current = Math.Min(1.0, owner.speechLevel / 60.0);
#endif
                strength += (current - strength) * (current > strength ? 0.54 : 0.18);
                Invalidate();
            }

            protected override void OnPaint(PaintEventArgs e)
            {
                base.OnPaint(e);
                e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                bool writing = processing || owner.decoding != null;
                bool listening = source != null || owner.capture != null || owner.Listening;
                using (SolidBrush brush = new SolidBrush(SystemInformation.HighContrast ? SystemColors.WindowText : Accent))
                {
                    for (int i = -1; i <= 1; ++i)
                    {
                        double cycle = phase * 9.2 - i * 1.18;
                        double swing = Math.Sin(cycle);
                        double length = i == 0 ? 24 : 17.5;
                        double x = 17 + i * 7.8, y = 17 + i * 1.1;
                        if (writing)
                        {
                            x += 1.7 * Math.Cos(cycle);
                            y += 3.1 * swing;
                            length -= 2.5 * (1 - Math.Cos(cycle));
                        }
                        else if (listening)
                        {
                            y -= swing * (0.65 + 1.45 * strength);
                            length += strength * (4.4 + 1.8 * Math.Cos(cycle)) - 2.1;
                        }
                        else if (reviewing)
                        {
                            // A single staggered lift in the mark. No animation
                            // ever overlays, erases or retypes the Review field.
                            double part = Math.Min(1, Math.Max(0, (phase - (i+1)*0.058)/0.34));
                            double lift = Math.Pow(Math.Sin(Math.PI*part), 2);
                            x += 1.15 * lift;
                            y -= 4.0 * lift;
                            length -= (i == 0 ? 4 : 2) * lift;
                        }
                        float d = (float)(length * 0.1575), h = (float)length / 2;
                        float a = (float)x, b = (float)y;
                        const float w = 2.05f;
                        e.Graphics.FillPolygon(brush, new PointF[] {
                            new PointF(a+d-w,b-h), new PointF(a+d+w,b-h),
                            new PointF(a-d+w,b+h), new PointF(a-d-w,b+h)
                        });
                    }
                }
            }

            protected override void Dispose(bool disposing)
            {
                if (disposing) { pulse.Dispose(); source = null; }
                base.Dispose(disposing);
            }
        }
    }
}
