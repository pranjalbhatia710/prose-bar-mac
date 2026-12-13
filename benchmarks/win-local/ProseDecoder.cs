using System;
using System.IO;
using System.Text;
using SherpaOnnx;

// An app-owned, single-session decoder using anonymous stdin/stdout pipes.
// Audio is little-endian 16-bit PCM, 16 kHz mono. No microphone, transcript
// files, network interface, model path from the stream or shell command.
internal static class ProseDecoder
{
    private static int Main(string[] args)
    {
        if (!Environment.Is64BitProcess || args.Length != 1 || args[0] != "--local-pcm") return 2;
        try
        {
            // The package defines a parameterless struct constructor, which
            // the older framework C# compiler can otherwise silently skip.
            OfflineRecognizerConfig cfg = (OfflineRecognizerConfig)Activator.CreateInstance(typeof(OfflineRecognizerConfig));
            cfg.FeatConfig.SampleRate = 16000;
            cfg.FeatConfig.FeatureDim = 80;
            cfg.ModelConfig.Provider = "cpu";
            // Two threads won both orders of the 1-4 thread hosted CPU trial.
            cfg.ModelConfig.NumThreads = Math.Max(1, Math.Min(2, Environment.ProcessorCount));
            cfg.ModelConfig.ModelType = "nemo_transducer";
            cfg.ModelConfig.Transducer.Encoder = "encoder.int8.onnx";
            cfg.ModelConfig.Transducer.Decoder = "decoder.int8.onnx";
            cfg.ModelConfig.Transducer.Joiner = "joiner.int8.onnx";
            cfg.ModelConfig.Tokens = "tokens.txt";
            cfg.DecodingMethod = "greedy_search";
            using (OfflineRecognizer session = new OfflineRecognizer(cfg))
            using (BinaryReader source = new BinaryReader(Console.OpenStandardInput()))
            using (BinaryWriter dest = new BinaryWriter(Console.OpenStandardOutput()))
            {
                dest.Write(0x50525331);
                dest.Flush();
                while (true)
                {
                    int count = source.ReadInt32();
                    if (count == 0) return 0;
                    if (count < 2 || count > 16000 * 2 * 46 || count % 2 != 0) return 3;
                    byte[] data = source.ReadBytes(count);
                    if (data.Length != count) return 4;
                    float[] input = new float[count / 2];
                    double power = 0;
                    int active = 0;
                    for (int i = 0; i < input.Length; ++i) {
                        input[i] = BitConverter.ToInt16(data, 2 * i) / 32768.0f;
                        power += input[i] * input[i];
                        if (i % 160 == 159) {
                            if (power > 0.00016) ++active;
                            power = 0;
                        }
                    }
                    Array.Clear(data, 0, data.Length);
                    string text = "";
                    if (active >= 4 && input.Length >= 1600)
                    {
                        using (OfflineStream stream = session.CreateStream())
                        {
                            stream.AcceptWaveform(16000, input);
                            session.Decode(stream);
                            text = (stream.Result.Text ?? "").Trim();
                        }
                    }
                    Array.Clear(input, 0, input.Length);
                    byte[] words = Encoding.UTF8.GetBytes(text);
                    if (words.Length > 65536) return 5;
                    dest.Write(words.Length);
                    dest.Write(words);
                    dest.Flush();
                }
            }
        }
        catch (EndOfStreamException) { return 0; }
        catch (Exception e) { Console.Error.WriteLine("Local decoder: " + e.GetType().Name); return 6; }
    }
}
