using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace ProseWindows
{
    // Download only after the user explicitly chooses the model. Once loaded,
    // a single CPU process serves this app until it closes or changes engine.
    internal static class Parakeet
    {
        internal const string Version = "Parakeet TDT v3 0.6B INT8 / sherpa-onnx 2.0.4 x64 CPU";
        internal const string ModelHash = "1afbe69c1ffdabee94755f42e4daf1d93549131a3da11356bda84fcef0f2c479";
        private const string Base = "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/ed5d745623472f97cfc2e6c2916ee248798fc5a8/";
        private static readonly string Home = Path.Combine(Environment.GetFolderPath(
            Environment.SpecialFolder.LocalApplicationData), "Prose", "Windows");
        private static string Folder {
            get {
                if (Program.IsFixture && Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") == "github-hosted")
                    return Path.Combine(Environment.GetEnvironmentVariable("RUNNER_TEMP"), "prose-parakeet-v3-int8");
                return Path.Combine(Home, "parakeet-v3-int8");
            }
        }
        private static readonly string Choice = Path.Combine(Home, "parakeet-selected.txt");
        private static readonly string Bin = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "decoder");
        private sealed class Part
        {
            internal readonly string FileName, Hash;
            internal readonly long Bytes;
            internal Part(string name, long size, string digest) { FileName = name; Bytes = size; Hash = digest; }
        }
        private static readonly Part[] Weights = {
            new Part("encoder.int8.onnx",652282294,ModelHash),
            new Part("decoder.int8.onnx",11845274,"0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5"),
            new Part("joiner.int8.onnx",6355277,"cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98"),
            new Part("tokens.txt",93939,"d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d")
        };
        private static readonly Part[] Libraries = {
            new Part("sherpa-onnx.dll",56832,"07d1ecb38c5fd1fe066f6070d3436007b2704167b766d1231bf7f52f6999946b"),
            new Part("sherpa-onnx-c-api.dll",5864960,"ed3560d8abd22766f97c873c00e51701fa92be2a2b9a20646e21a8cde681fb6a"),
            new Part("onnxruntime.dll",17799168,"7f66f939a881baf4f46a2216496798edf4a1429878b646d12674aa62f27d8a25")
        };
        internal static bool Supported {
            get { return LocalModel.Supported && File.Exists(Path.Combine(Bin,"ProseDecoder.exe")); }
        }
        internal static bool IsInstalled {
            get {
                if (!Supported) return false;
                try {
                    foreach (Part p in Weights) {
                        FileInfo f = new FileInfo(Path.Combine(Folder, p.FileName));
                        if (!f.Exists || f.Length != p.Bytes) return false;
                    }
                    return true;
                } catch (IOException) { return false; }
                catch (UnauthorizedAccessException) { return false; }
            }
        }
        internal static bool Selected {
            get {
                if (Program.IsFixture || !IsInstalled) return false;
                try { return File.Exists(Choice) && new FileInfo(Choice).Length < 40 &&
                      File.ReadAllText(Choice) == "parakeet"; }
                catch (IOException) { return false; }
                catch (UnauthorizedAccessException) { return false; }
            }
        }
        internal static void Choose(bool enabled)
        {
            if (Program.IsFixture) return;
            if (enabled && !IsInstalled) throw new InvalidDataException("Install the local speech model first.");
            if (!enabled) {
                Release();
                if (!File.Exists(Choice)) return;
            }
            Directory.CreateDirectory(Home);
            File.WriteAllText(Choice,enabled ? "parakeet" : "off",Encoding.ASCII);
        }
        internal static void EnsureInstalled(CancellationToken cancel)
        {
            EnsureInstalled(delegate { },cancel);
        }
        internal static void EnsureInstalled(Action<string> progress, CancellationToken cancel)
        {
            if (!Supported) throw new PlatformNotSupportedException("Extract the complete x64 Windows app first.");
            if (Program.IsFixture && Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted")
                throw new InvalidOperationException("Use a hosted Windows runner for fixtures.");
            Directory.CreateDirectory(Folder);
            foreach (Part p in Weights) {
                cancel.ThrowIfCancellationRequested();
                LocalModel.Fetch(Base+p.FileName, Folder, p.FileName, p.Hash, p.Bytes,
                                 "Parakeet " + p.FileName.Split('.')[0], progress, cancel);
            }
            progress("Loading the local speech model…");
            Prepare(cancel);
        }

        private static readonly object Gate = new object();
        private static readonly List<FileStream> Files = new List<FileStream>();
        private static Process worker;
        private static BinaryWriter send;
        private static BinaryReader receive;

        private static void Pin(string root, Part part, CancellationToken stop)
        {
            stop.ThrowIfCancellationRequested();
            string path = Path.Combine(root, part.FileName);
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                throw new InvalidDataException("Unexpected link in speech files.");
            FileStream f = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            Files.Add(f);
            if (f.Length != part.Bytes || !LocalModel.Matches(f,part.Hash,stop))
                throw new InvalidDataException("Speech files do not match the selected version.");
        }

        private static void Stop(Process p)
        {
            if (p == null) return;
            try { if (!p.HasExited) p.Kill(); }
            catch (InvalidOperationException) { }
            catch (System.ComponentModel.Win32Exception) { }
        }

        private static void Cleanup()
        {
            Process old = worker;
            worker = null;
            send = null;
            receive = null;
            if (old != null) {
                Stop(old);
                old.Dispose();
            }
            foreach (FileStream f in Files) f.Dispose();
            Files.Clear();
        }
        internal static void Release() { lock (Gate) Cleanup(); }

        internal static void Prepare(CancellationToken stop)
        {
            lock (Gate)
            {
                stop.ThrowIfCancellationRequested();
                if (worker != null && !worker.HasExited) return;
                Cleanup();
                try {
                    Stopwatch timing = StartupCheck.Enabled ? Stopwatch.StartNew() : null;
                    if (!IsInstalled) throw new InvalidDataException("Install Parakeet in Speech settings.");
                    foreach (Part p in Libraries) Pin(Bin,p,stop);
                    foreach (Part p in Weights) Pin(Folder,p,stop);
                    stop.ThrowIfCancellationRequested();
                    if (timing != null) { StartupCheck.VerificationMs = timing.ElapsedMilliseconds; timing.Restart(); }
                    ProcessStartInfo start = new ProcessStartInfo(Path.Combine(Bin,"ProseDecoder.exe"),"--local-pcm");
                    start.CreateNoWindow = true;
                    start.UseShellExecute = false;
                    start.WorkingDirectory = Folder;
                    start.RedirectStandardInput = start.RedirectStandardOutput = true;
                    start.RedirectStandardError = true;
                    start.EnvironmentVariables.Clear();
                    start.EnvironmentVariables["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
                    start.EnvironmentVariables["WINDIR"] = start.EnvironmentVariables["SystemRoot"];
                    start.EnvironmentVariables["PATH"] = Environment.SystemDirectory;
                    start.EnvironmentVariables["TEMP"] = start.EnvironmentVariables["TMP"] = Path.GetTempPath();
                    Process child = Process.Start(start);
                    worker = child;
                    // Drain library diagnostics without displaying or saving their text.
                    child.ErrorDataReceived += delegate { };
                    child.BeginErrorReadLine();
                    using (CancellationTokenSource deadline = CancellationTokenSource.CreateLinkedTokenSource(stop))
                    using (deadline.Token.Register(delegate { Stop(child); }))
                    {
                        deadline.CancelAfter(45000);
                        send = new BinaryWriter(child.StandardInput.BaseStream);
                        receive = new BinaryReader(child.StandardOutput.BaseStream);
                        if (receive.ReadInt32() != 0x50525331) throw new InvalidDataException("Decoder unavailable.");
                        deadline.Token.ThrowIfCancellationRequested();
                        if (timing != null) StartupCheck.WorkerMs = timing.ElapsedMilliseconds;
                    }
                } catch {
                    Cleanup();
                    stop.ThrowIfCancellationRequested();
                    throw;
                }
            }
        }

        // Both WaveCapture and evaluation use 16-bit mono PCM WAV. Parse RIFF
        // boundaries rather than assuming the data starts at byte 44.
        private static int Audio(byte[] wav, out int count)
        {
            if (wav == null || wav.Length < 44 || wav.Length > 16000*2*46+4096 ||
                BitConverter.ToUInt32(wav,0) != 0x46464952 || BitConverter.ToUInt32(wav,8) != 0x45564157 ||
                BitConverter.ToUInt32(wav,4) != wav.Length-8) throw new InvalidDataException("Bad WAV header.");
            bool pcm = false;
            for (int i=12; i+8<=wav.Length;) {
                int n = BitConverter.ToInt32(wav,i+4);
                if (n<0 || n>wav.Length-i-8) break;
                uint tag = BitConverter.ToUInt32(wav,i);
                if (tag == 0x20746d66 && n>=16) {
                    pcm = BitConverter.ToUInt16(wav,i+8) == 1 && BitConverter.ToUInt16(wav,i+10) == 1 &&
                          BitConverter.ToInt32(wav,i+12) == 16000 && BitConverter.ToUInt16(wav,i+22) == 16;
                } else if (tag == 0x61746164 && pcm && n>0 && n%2==0 && n<=16000*2*46) {
                    count=n;
                    return i+8;
                }
                i+=8+n+(n&1);
            }
            throw new InvalidDataException("Expected mono 16 kHz PCM.");
        }

        internal static string Decode(byte[] wave, CancellationToken cancel)
        {
            int count;
            int offset = Audio(wave,out count);
            lock (Gate)
            {
                Prepare(cancel);
                Process child = worker;
                try {
                    using (CancellationTokenSource deadline = CancellationTokenSource.CreateLinkedTokenSource(cancel))
                    using (deadline.Token.Register(delegate { Stop(child); }))
                    {
                        deadline.CancelAfter(60000);
                        send.Write(count);
                        send.Write(wave,offset,count);
                        send.Flush();
                        int length = receive.ReadInt32();
                        if (length < 0 || length > 65536) throw new InvalidDataException("Invalid speech result.");
                        byte[] words = receive.ReadBytes(length);
                        if (words.Length != length) throw new EndOfStreamException();
                        string text = new UTF8Encoding(false,true).GetString(words);
                        Array.Clear(words,0,words.Length);
                        deadline.Token.ThrowIfCancellationRequested();
                        if (text.IndexOf('\0') >= 0) throw new InvalidDataException("Unexpected transcript.");
                        return Regex.Replace(text.Trim(),@"\s+"," ");
                    }
                } catch {
                    Cleanup();
                    cancel.ThrowIfCancellationRequested();
                    throw;
                }
            }
        }
    }
}
