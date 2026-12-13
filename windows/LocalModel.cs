using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Runtime.Serialization;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace ProseWindows
{
    [DataContract]
    internal sealed class DecoderStats
    {
        [DataMember] public bool reusedVerifiedFiles = false;
        [DataMember] public long prepareMs = 0, processMs = 0;
        [DataMember] public int exitCode = -1, stdoutChars = 0, stderrChars = 0, audioContext = 0;
        [DataMember] public string diagnostic = "preparing";
    }

    // Only explicit setup calls EnsureInstalled. Decode has no network path.
    internal static class LocalModel
    {
        internal const string Version = "whisper.cpp v1.9.2 CPU x64 / small.en Q5_1";
        internal const string Revision = "5359861c739e955e79d9a303bcbc70fb988958b1";
        internal const string RuntimeHash = "49dcc16de826f20bd53d44f947a1ae49dfa81f86cad67a64d80820cb192d674a";
        internal const string ModelHash = "bfdff4894dcb76bbf647d56263ea2a96645423f1669176f4844a1bf8e478ad30";
        private const string Archive = "whisper-bin-x64.zip";
        private const string Weights = "ggml-small.en-q5_1.bin";
        private const long WeightBytes = 190098681;
        private const long ZipLimit = 12 * 1024 * 1024;
        private const string ReleaseUrl = "https://github.com/ggml-org/whisper.cpp/releases/download/v1.9.2/" + Archive;
        private const string Model = "https://huggingface.co/ggerganov/whisper.cpp/resolve/" + Revision + "/" + Weights;
        private static readonly string Home = Path.Combine(Environment.GetFolderPath(
            Environment.SpecialFolder.LocalApplicationData), "Prose", "Windows");
        internal static readonly string Folder = Path.Combine(Home, "whisper-1.9.2-small-en-q5_1");
        private static readonly string Choice = Path.Combine(Home, "speech-choice.txt");

        internal static bool Supported
        {
            get { return Environment.Is64BitOperatingSystem &&
                String.Equals(Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE"), "AMD64", StringComparison.OrdinalIgnoreCase); }
        }

        internal static bool HasFiles(string root)
        {
            return File.Exists(Path.Combine(root, Archive)) && File.Exists(Path.Combine(root, Weights));
        }

        internal static bool IsSelected()
        {
            try { return Supported && HasFiles(Folder) && File.Exists(Choice) &&
                new FileInfo(Choice).Length < 40 && File.ReadAllText(Choice) == "whisper"; }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
        }

        internal static void Select(bool enabled)
        {
            Directory.CreateDirectory(Home);
            File.WriteAllText(Choice, enabled ? "whisper" : "windows", Encoding.ASCII);
        }

        internal static bool Matches(Stream input, string digest)
        {
            using (SHA256 sha = SHA256.Create())
            {
                string actual = BitConverter.ToString(sha.ComputeHash(input)).Replace("-", "");
                return String.Equals(actual, digest, StringComparison.OrdinalIgnoreCase);
            }
        }

        internal static void EnsureInstalled(string root, Action<string> progress, CancellationToken stop)
        {
            if (!Supported) throw new PlatformNotSupportedException("Whisper requires x64 Windows.");
            Directory.CreateDirectory(root);
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            Fetch(ReleaseUrl, root, Archive, RuntimeHash, ZipLimit, "Windows engine", progress, stop);
            Fetch(Model, root, Weights, ModelHash, WeightBytes, "English model", progress, stop);
        }

        internal static bool Allowed(Uri uri)
        {
            string host = uri.IdnHost.ToLowerInvariant();
            return uri.Scheme == Uri.UriSchemeHttps && uri.IsDefaultPort && uri.UserInfo.Length == 0 &&
                (host == "github.com" || host.EndsWith(".githubusercontent.com", StringComparison.Ordinal) ||
                host == "huggingface.co" || host.EndsWith(".huggingface.co", StringComparison.Ordinal) ||
                host.EndsWith(".hf.co", StringComparison.Ordinal));
        }

        private static void Fetch(string address, string root, string name, string digest, long limit,
            string label, Action<string> progress, CancellationToken stop)
        {
            string target = Path.Combine(root, name);
            stop.ThrowIfCancellationRequested();
            progress("Checking " + label + "…");
            if (File.Exists(target))
            {
                using (FileStream old = File.OpenRead(target))
                    if (old.Length <= limit && Matches(old, digest)) return;
            }
            string partial = target + "." + Guid.NewGuid().ToString("N") + ".part";
            try
            {
                Uri uri = new Uri(address);
                for (int hop = 0; hop < 8; hop++)
                {
                    stop.ThrowIfCancellationRequested();
                    if (!Allowed(uri)) throw new InvalidDataException("Unexpected download host.");
                    HttpWebRequest request = (HttpWebRequest)WebRequest.Create(uri);
                    request.AllowAutoRedirect = false;
                    request.UserAgent = "ProseWindows-LocalSetup/1.0";
                    request.Timeout = 25000;
                    request.ReadWriteTimeout = 25000;
                    using (stop.Register(request.Abort))
                    using (HttpWebResponse response = (HttpWebResponse)request.GetResponse())
                    {
                        int code = (int)response.StatusCode;
                        if (code >= 300 && code < 400)
                        {
                            uri = new Uri(uri, response.Headers["Location"]);
                            continue;
                        }
                        if (code != 200 || response.ContentLength > limit)
                            throw new InvalidDataException("Unexpected download size or response.");
                        using (Stream input = response.GetResponseStream())
                        using (FileStream output = new FileStream(partial, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                        {
                            byte[] buffer = new byte[65536];
                            int read;
                            long total = 0, last = -1;
                            while ((read = input.Read(buffer, 0, buffer.Length)) > 0)
                            {
                                stop.ThrowIfCancellationRequested();
                                total += read;
                                if (total > limit) throw new InvalidDataException("Download exceeded its size limit.");
                                output.Write(buffer, 0, read);
                                if (total / 1000000 != last)
                                {
                                    last = total / 1000000;
                                    progress(label + "  ·  " + last + " MB downloaded");
                                }
                            }
                            if (name == Weights && total != WeightBytes)
                                throw new InvalidDataException("Incomplete model.");
                        }
                    }
                    progress("Verifying " + label + "…");
                    using (FileStream fresh = File.OpenRead(partial))
                        if (!Matches(fresh, digest)) throw new InvalidDataException("Unexpected file digest.");
                    stop.ThrowIfCancellationRequested();
                    if (File.Exists(target)) File.Replace(partial, target, null);
                    else File.Move(partial, target);
                    return;
                }
                throw new InvalidDataException("Unexpected redirect chain.");
            }
            finally { if (File.Exists(partial)) File.Delete(partial); }
        }

        private static void ExtractEngine(Stream stream, string work)
        {
            long size = 0;
            stream.Position = 0;
            using (ZipArchive archive = new ZipArchive(stream, ZipArchiveMode.Read, true))
            {
                foreach (ZipArchiveEntry entry in archive.Entries)
                {
                    string leaf = Path.GetFileName(entry.FullName);
                    if (leaf != "whisper-cli.exe" &&
                        !Regex.IsMatch(leaf, @"^[A-Za-z0-9_.+-]+\.dll$", RegexOptions.IgnoreCase)) continue;
                    size += entry.Length;
                    if (size > 96 * 1024 * 1024) throw new InvalidDataException("Unexpected runtime expansion.");
                    using (Stream input = entry.Open())
                    using (FileStream output = new FileStream(Path.Combine(work, leaf), FileMode.CreateNew, FileAccess.Write))
                        input.CopyTo(output);
                }
            }
            if (!File.Exists(Path.Combine(work, "whisper-cli.exe")))
                throw new InvalidDataException("Missing whisper-cli.");
        }

        private static readonly object SessionLock = new object();
        private static VerifiedFiles session;

        private sealed class VerifiedFiles : IDisposable
        {
            internal readonly string Root, Work;
            private readonly List<FileStream> handles = new List<FileStream>();

            internal VerifiedFiles(string root, CancellationToken cancel)
            {
                Root = root;
                Work = Path.Combine(root, "run-" + Guid.NewGuid().ToString("N"));
                try
                {
                    FileStream model = File.OpenRead(Path.Combine(root, Weights));
                    handles.Add(model);
                    FileStream zip = File.OpenRead(Path.Combine(root, Archive));
                    handles.Add(zip);
                    if (model.Length != WeightBytes || zip.Length > ZipLimit ||
                        !Matches(model, ModelHash) || !Matches(zip, RuntimeHash))
                        throw new InvalidDataException("Speech files did not match their pinned hashes.");
                    cancel.ThrowIfCancellationRequested();
                    Directory.CreateDirectory(Work);
                    ExtractEngine(zip, Work);
                    foreach (string file in Directory.GetFiles(Work)) handles.Add(File.OpenRead(file));
                }
                catch { Dispose(); throw; }
            }

            public void Dispose()
            {
                foreach (FileStream stream in handles) stream.Dispose();
                handles.Clear();
                try { if (Directory.Exists(Work)) Directory.Delete(Work, true); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }

        // One validation per session. Keep Windows read locks on weights, archive,
        // executable and DLLs until switching engines or closing the application.
        internal static void Release()
        {
            lock (SessionLock)
            {
                if (session != null) session.Dispose();
                session = null;
            }
        }

        internal static string Decode(string root, byte[] wave, CancellationToken cancel, DecoderStats stats = null)
        {
            cancel.ThrowIfCancellationRequested();
            if (wave == null || wave.Length < 44 || wave.Length > 1500000)
                throw new InvalidDataException("Invalid WAV size.");
            if (stats == null) stats = new DecoderStats();
            Stopwatch elapsed = Stopwatch.StartNew();
            lock (SessionLock)
            {
                cancel.ThrowIfCancellationRequested();
                if (session != null && session.Root != root) Release();
                stats.reusedVerifiedFiles = session != null;
                if (session == null) session = new VerifiedFiles(root, cancel);
                stats.prepareMs = elapsed.ElapsedMilliseconds;
                stats.diagnostic = "launch";
                elapsed.Restart();
                try { return Recognize(session.Work, wave, cancel, stats); }
                finally { stats.processMs = elapsed.ElapsedMilliseconds; }
            }
        }

        // Each encoder position covers two 160-sample mel hops, or 20 ms
        // at 16 kHz. Additional WAV chunks only enlarge this conservative bound.
        internal static int AudioContext(byte[] wave)
        {
            if (wave.Length < 44 || BitConverter.ToUInt16(wave, 20) != 1 ||
                BitConverter.ToUInt16(wave, 22) != 1 || BitConverter.ToInt32(wave, 24) != 16000 ||
                BitConverter.ToUInt16(wave, 34) != 16) return 0;
            int bytes = wave.Length - 44;
            if (bytes > 15 * 32000) return 0; // Full context for long or multi-window takes.
            int tokens = (bytes + 639) / 640 + 100; // Two seconds of trailing headroom.
            return Math.Max(256, ((tokens + 63) / 64) * 64);
        }

        private static string Recognize(string work, byte[] wave, CancellationToken cancel, DecoderStats stats)
        {
            int threads = Math.Min(Environment.ProcessorCount, 4);
            stats.audioContext = AudioContext(wave);
            // v1.9.2 cli.cpp:1045-1052 defaults the output basename to the input.
            // Stdin "-" would disable the segment callback. A non-dash basename
            // keeps that callback on stdout. No output-format flag means no file.
            ProcessStartInfo start = new ProcessStartInfo(Path.Combine(work, "whisper-cli.exe"),
                "-m ..\\" + Weights + " -l en -t " + threads + " -ac " + stats.audioContext +
                " -ng -nt -np -nf -of prose -f -");
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.WorkingDirectory = work;
            start.RedirectStandardInput = true;
            start.RedirectStandardOutput = true;
            start.RedirectStandardError = true;
            start.StandardOutputEncoding = Encoding.UTF8;
            start.EnvironmentVariables.Clear();
            start.EnvironmentVariables["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            start.EnvironmentVariables["WINDIR"] = start.EnvironmentVariables["SystemRoot"];
            start.EnvironmentVariables["PATH"] = Environment.SystemDirectory;
            start.EnvironmentVariables["TEMP"] = work;
            start.EnvironmentVariables["TMP"] = work;
            cancel.ThrowIfCancellationRequested();
            using (Process child = Process.Start(start))
            using (CancellationTokenSource timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel))
            using (timeout.Token.Register(delegate
            {
                try { if (!child.HasExited) child.Kill(); }
                catch (InvalidOperationException) { }
                catch (System.ComponentModel.Win32Exception) { }
            }))
            {
                timeout.CancelAfter(60000);
                try
                {
                    stats.diagnostic = "pipe";
                    Task<string> output = child.StandardOutput.ReadToEndAsync();
                    Task<string> errors = child.StandardError.ReadToEndAsync();
                    child.StandardInput.BaseStream.Write(wave, 0, wave.Length);
                    child.StandardInput.Close();
                    if (!child.WaitForExit(60000)) throw new TimeoutException();
                    timeout.Token.ThrowIfCancellationRequested();
                    stats.exitCode = child.ExitCode;
                    if (!Task.WaitAll(new Task[] { output, errors }, 3000)) throw new TimeoutException();
                    stats.stdoutChars = output.Result.Length;
                    stats.stderrChars = errors.Result.Length;
                    string text = output.Result.Trim();
                    stats.diagnostic = errors.Result.Contains("without any other '--output") ? "no-output-writer" :
                        errors.Result.Contains("failed to read audio") ? "input-decode-failed" :
                        errors.Result.Contains("failed to load") ? "model-load-failed" :
                        child.ExitCode != 0 ? "process-error" : text.Length == 0 ? "empty-result" : "received";
                    if (child.ExitCode != 0) throw new InvalidOperationException("Whisper did not return a transcript.");
                    if (Directory.GetFiles(work, "prose*").Length != 0)
                        throw new InvalidDataException("Unexpected speech output file.");
                    if (text.Length > 16000 || text.IndexOf('\0') >= 0)
                        throw new InvalidDataException("Unexpected transcript.");
                    return Regex.Replace(text, @"\s+", " ");
                }
                finally
                {
                    if (!child.HasExited) { child.Kill(); child.WaitForExit(3000); }
                }
            }
        }
    }
}
