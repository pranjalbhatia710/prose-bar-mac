using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace ProseWindows
{
    // A single fixed buffer, owned by this take. The driver never sees a file.
    internal sealed class WaveCapture : IDisposable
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
        private readonly byte[] pcm = new byte[45 * Rate * 2];
        private readonly uint size = (uint)Marshal.SizeOf(typeof(Header));
        private GCHandle pin;
        private IntPtr device, header;
        private bool prepared;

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
                pin = GCHandle.Alloc(pcm, GCHandleType.Pinned);
                header = Marshal.AllocHGlobal((int)size);
                Header info = new Header { Data = pin.AddrOfPinnedObject(), Capacity = (uint)pcm.Length,
                    Recorded = 0, User = IntPtr.Zero, Flags = 0, Loops = 0, Next = IntPtr.Zero, Reserved = IntPtr.Zero };
                Marshal.StructureToPtr(info, header, false);
                Check(waveInPrepareHeader(device, header, size));
                prepared = true;
                Check(waveInAddBuffer(device, header, size));
                Check(waveInStart(device));
            }
            catch { Dispose(); throw; }
        }

        internal byte[] End()
        {
            Check(waveInStop(device));
            Header info = (Header)Marshal.PtrToStructure(header, typeof(Header));
            if ((info.Flags & 1) == 0) throw new InvalidDataException("Incomplete microphone buffer.");
            return Pack(pcm, checked((int)info.Recorded));
        }

        internal static byte[] Pack(byte[] samples, int count)
        {
            if (count < 6400 || count > samples.Length || count % 2 != 0)
                throw new InvalidDataException("No complete phrase.");
            bool audible = false;
            for (int i = 0; i < count; i += 2)
            {
                if (Math.Abs((int)BitConverter.ToInt16(samples, i)) >= 128) { audible = true; break; }
            }
            if (!audible) throw new InvalidDataException("No audible signal.");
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
            bool released = !prepared;
            if (device != IntPtr.Zero)
            {
                waveInReset(device);
                if (prepared) released = waveInUnprepareHeader(device, header, size) == 0;
                if (waveInClose(device) == 0) released = true;
                device = IntPtr.Zero;
            }
            Array.Clear(pcm, 0, pcm.Length);
            // Never give a driver a dangling pointer if release was refused.
            if (!released) return;
            prepared = false;
            if (pin.IsAllocated) pin.Free();
            if (header != IntPtr.Zero) Marshal.FreeHGlobal(header);
            header = IntPtr.Zero;
        }
    }
}
