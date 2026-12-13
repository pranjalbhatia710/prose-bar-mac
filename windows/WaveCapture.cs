using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace ProseWindows
{
    internal interface IVoiceTake : IDisposable
    {
        double Level { get; }
        byte[] End();
    }

    // A bounded ring of 64 ms driver buffers. Only returned blocks enter the take.
    // The audio device never sees a file or the review text.
    internal sealed class WaveCapture : IVoiceTake
    {
        [StructLayout(LayoutKind.Sequential, Pack = 2)]
        private struct Format
        {
            public ushort Tag, Channels;
            public uint Rate, BytesPerSecond;
            public ushort Align, Bits, Extra;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Header
        {
            public IntPtr Data;
            public uint Capacity, Recorded;
            public IntPtr User;
            public uint Flags, Loops;
            public IntPtr Next, Reserved;
        }

        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInOpen(out IntPtr device, uint index, ref Format format,
            IntPtr callback, IntPtr instance, uint flags);
        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInPrepareHeader(IntPtr device, IntPtr header, uint size);
        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInAddBuffer(IntPtr device, IntPtr header, uint size);
        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInStart(IntPtr device);
        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInStop(IntPtr device);
        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInReset(IntPtr device);
        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInUnprepareHeader(IntPtr device, IntPtr header, uint size);
        [DllImport("winmm.dll", ExactSpelling = true)]
        private static extern uint waveInClose(IntPtr device);

        private const int Rate = 16000;
        internal const int Block = 2048;
        private const int Slots = 32;
        private readonly Take take = new Take();
        private readonly byte[] ring = new byte[Slots * Block];
        private readonly IntPtr[] headers = new IntPtr[Slots];
        private readonly uint size = (uint)Marshal.SizeOf(typeof(Header));
        private readonly System.Windows.Forms.Timer meter = new System.Windows.Forms.Timer { Interval = 22 };
        private GCHandle pin;
        private IntPtr device;
        private int prepared, next;
        private bool interrupted, disposed;
        public double Level { get { return take.Level; } }

        // Both the fixture and the live path use the same bounded assembler.
        internal sealed class Take : IVoiceTake
        {
            private readonly byte[] pcm = new byte[45 * Rate * 2];
            private int used;
            public double Level { get; private set; }
            internal bool Full { get { return used == pcm.Length; } }

            internal void Append(byte[] data, int offset, int count, bool final)
            {
                if (data == null || offset < 0 || count < 0 || count > Block || (count & 1) != 0 ||
                    count > data.Length || offset > data.Length - count || (!final && count != Block))
                    throw new InvalidDataException("Incomplete audio block.");
                int bytes = Math.Min(count, pcm.Length - used);
                if (bytes == 0) return;
                Buffer.BlockCopy(data,offset,pcm,used,bytes);
                Level = Writer.Envelope(pcm,used,used+bytes);
                used += bytes;
            }
            internal byte[] Finish() { return Pack(pcm,used); }
            public byte[] End() { return Finish(); }
            public void Dispose()
            {
                Array.Clear(pcm,0,pcm.Length);
                used = 0;
                Level = 0;
            }
        }

        private static void Check(uint result)
        {
            if (result != 0) throw new InvalidOperationException("The microphone is unavailable.");
        }

        internal WaveCapture()
        {
            Format format = new Format { Tag = 1, Channels = 1, Rate = Rate, BytesPerSecond = Rate * 2,
                Align = 2, Bits = 16, Extra = 0 };
            try
            {
                Check(waveInOpen(out device, UInt32.MaxValue, ref format, IntPtr.Zero, IntPtr.Zero, 0));
                pin = GCHandle.Alloc(ring, GCHandleType.Pinned);
                for (int slot = 0; slot < Slots; slot++)
                {
                    IntPtr header = headers[slot] = Marshal.AllocHGlobal((int)size);
                    Header info = new Header { Data = IntPtr.Add(pin.AddrOfPinnedObject(),slot * Block), Capacity = Block,
                        Recorded = 0, User = IntPtr.Zero, Flags = 0, Loops = 0, Next = IntPtr.Zero, Reserved = IntPtr.Zero };
                    Marshal.StructureToPtr(info, header, false);
                    Check(waveInPrepareHeader(device, header, size));
                    prepared++;
                    Check(waveInAddBuffer(device, header, size));
                }
                Check(waveInStart(device));
                meter.Tick += Poll;
                meter.Start();
            }
            catch { Dispose(); throw; }
        }

        private void Poll(object sender, EventArgs args)
        {
            if (disposed || interrupted || take.Full) return;
            try
            {
                Drain(false);
                if (take.Full) { meter.Stop(); Check(waveInStop(device)); }
            }
            catch (Exception)
            {
                interrupted = true;
                meter.Stop();
                waveInReset(device);
            }
        }

        private void Drain(bool finishing)
        {
            // All queued slots completed before the UI could retire a single
            // one. There may be a gap. Never join the two sides silently.
            int last = (next + Slots - 1) % Slots;
            Header tail = (Header)Marshal.PtrToStructure(headers[last],typeof(Header));
            if ((tail.Flags & 1) != 0) throw new InvalidDataException("Capture overrun.");
            for (int i = 0; i < Slots && !take.Full; i++)
            {
                IntPtr header = headers[next];
                Header info = (Header)Marshal.PtrToStructure(header,typeof(Header));
                if ((info.Flags & 1) == 0) return;
                int bytes = checked((int)info.Recorded);
                take.Append(ring,next * Block,bytes,finishing);
                next = (next + 1) % Slots;
                if (finishing && bytes != Block) break;
                if (!finishing && !take.Full)
                {
                    // The UI could have stalled since the previous tail read.
                    // If the last outstanding buffer returned before we could
                    // replenish it, we cannot certify continuous audio.
                    int previousTail = (next + Slots - 2) % Slots;
                    Check(waveInAddBuffer(device,header,size));
                    Header previous = (Header)Marshal.PtrToStructure(headers[previousTail],typeof(Header));
                    if ((previous.Flags & 1) != 0) throw new InvalidDataException("Possible audio gap.");
                }
            }
        }

        public byte[] End()
        {
            meter.Stop();
            if (interrupted || disposed) throw new InvalidDataException("Capture was interrupted.");
            if (!take.Full)
            {
                Check(waveInStop(device));
                Drain(true);
            }
            return take.Finish();
        }

        internal static byte[] Pack(byte[] samples, int count)
        {
            if (count < 6400 || count > samples.Length || count % 2 != 0)
                throw new InvalidDataException("No complete phrase.");
            // Require four active 10 ms blocks, excluding constant offsets.
            // A single click should not be forwarded as a phrase.
            int active = 0;
            for (int i = 0; i + 320 <= count && active < 4; i += 320)
            {
                double sum = 0, power = 0;
                for (int j = i; j < i + 320; j += 2)
                {
                    double value = BitConverter.ToInt16(samples,j) / 32768.0;
                    sum += value;
                    power += value * value;
                }
                if (power - sum * sum / 160 > 160 * 0.000001) active++;
            }
            if (active < 4) throw new InvalidDataException("No sustained signal.");
            byte[] wave = new byte[count + 44];
            using (BinaryWriter output = new BinaryWriter(new MemoryStream(wave, true)))
            {
                output.Write(Encoding.ASCII.GetBytes("RIFF"));
                output.Write(count + 36);
                output.Write(Encoding.ASCII.GetBytes("WAVEfmt "));
                output.Write(16);
                output.Write((ushort)1);
                output.Write((ushort)1);
                output.Write(Rate);
                output.Write(Rate * 2);
                output.Write((ushort)2);
                output.Write((ushort)16);
                output.Write(Encoding.ASCII.GetBytes("data"));
                output.Write(count);
                output.Write(samples, 0, count);
            }
            return wave;
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            meter.Stop();
            meter.Dispose();
            take.Dispose();
            bool released = true;
            if (device != IntPtr.Zero)
            {
                waveInReset(device);
                for (int i = 0; i < prepared; i++)
                    if (waveInUnprepareHeader(device,headers[i],size) != 0) released = false;
                if (waveInClose(device) == 0) released = true;
                device = IntPtr.Zero;
            }
            // Never free memory a driver still owns.
            if (!released) return;
            Array.Clear(ring,0,ring.Length);
            if (pin.IsAllocated) pin.Free();
            foreach (IntPtr header in headers) if (header != IntPtr.Zero) Marshal.FreeHGlobal(header);
        }
    }
}
