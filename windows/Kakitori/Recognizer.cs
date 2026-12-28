using System.Diagnostics;
using System.Text;
using Kakitori.Core;
using Whisper.net;
using Whisper.net.LibraryLoader;
using Whisper.net.Logger;

namespace Kakitori;

/// <summary>
/// PC 内の Whisper で文字起こしする。音声は外へ送らない。
/// GPU（Vulkan）で動かし、使えなければ CPU に切り替える。
/// </summary>
internal sealed class Recognizer(string modelPath, GpuGuard gpu) : IDisposable
{
    private WhisperFactory? factory;
    // 読み込みの途中に使われるので、書き込みがほかのスレッドから見えるようにする
    private volatile bool usesGpu;

    public bool UsesGpu => usesGpu;
    public string Device => usesGpu ? "GPU" : "CPU";

    /// <summary>モデルを読み込む。GPU では1回目だけかかる準備も済ませる</summary>
    public async Task LoadAsync()
    {
        if (gpu.Enabled)
        {
            RuntimeOptions.RuntimeLibraryOrder = [RuntimeLibrary.Vulkan, RuntimeLibrary.Cpu];
            if (await TryLoadGpuAsync()) return;
        }
        else
        {
            // Vulkan 版は読み込むだけでドライバーに触るので、オフのときは読み込まない
            RuntimeOptions.RuntimeLibraryOrder = [RuntimeLibrary.Cpu];
        }
        factory = LoadCpu();
    }

    /// <summary>同時に2つは呼ばない（モデルとGPUの印を共有する）</summary>
    public async Task<string> RecognizeAsync(float[] samples, CancellationToken cancellationToken = default)
    {
        // GPU から切り替えた直後の読み込みに失敗していたら、ここで読み込み直す
        if (!usesGpu) return await TranscribeAsync(factory ??= LoadCpu(), samples, cancellationToken);
        try
        {
            gpu.Begin();
            return await TranscribeAsync(factory!, samples, cancellationToken);
        }
        // 打ち切りは GPU の失敗ではない
        catch (Exception) when (!cancellationToken.IsCancellationRequested)
        {
            // メモリ不足など。同じ録音を CPU でやり直し、終了するまで CPU を使う
            usesGpu = false;
            factory!.Dispose();
            // CPU の読み込みに失敗しても、破棄済みのモデルを残さない
            factory = null;
            factory = LoadCpu();
            return await TranscribeAsync(factory, samples, cancellationToken);
        }
        finally
        {
            gpu.End();
        }
    }

    /// <summary>同じ録音を CPU で文字起こしした時間を測る。結果は捨てる</summary>
    public async Task<TimeSpan> MeasureCpuAsync(float[] samples)
    {
        using var cpu = LoadCpu();
        var watch = Stopwatch.StartNew();
        await TranscribeAsync(cpu, samples);
        return watch.Elapsed;
    }

    public void Dispose() => factory?.Dispose();

    private async Task<bool> TryLoadGpuAsync()
    {
        var found = false;
        using var noGpu = new CancellationTokenSource();
        // GPU が無いと Whisper は黙って CPU で動くので、ログで見分けて、CPU での無駄な準備を止める
        using var logger = LogProvider.AddLogger((_, message) =>
        {
            if (message is null) return;
            if (message.Contains("using Vulkan") && message.Contains("backend")) found = true;
            if (message.Contains("no GPU found")) noGpu.Cancel();
        });
        WhisperFactory? loaded = null;
        try
        {
            gpu.Begin();
            loaded = WhisperFactory.FromPath(modelPath);
            if (RuntimeOptions.LoadedLibrary == RuntimeLibrary.Vulkan)
            {
                // シェーダーの準備は最初の認識で行われるので、無音で済ませておく
                await TranscribeAsync(loaded, new float[Audio.SampleRate], noGpu.Token);
            }
        }
        catch (Exception)
        {
            found = false;
        }
        finally
        {
            gpu.End();
        }
        if (!found)
        {
            loaded?.Dispose();
            return false;
        }
        factory = loaded;
        usesGpu = true;
        return true;
    }

    private WhisperFactory LoadCpu() =>
        WhisperFactory.FromPath(modelPath, new WhisperFactoryOptions { UseGpu = false });

    private static async Task<string> TranscribeAsync(WhisperFactory factory, float[] samples,
                                                      CancellationToken cancellationToken = default)
    {
        await using var processor = factory.CreateBuilder()
            .WithLanguage("ja")
            .WithThreads(Math.Max(1, Environment.ProcessorCount / 2))
            .Build();
        var text = new StringBuilder();
        await foreach (var segment in processor.ProcessAsync(samples, cancellationToken)) text.Append(segment.Text);
        return text.ToString().Trim();
    }
}
