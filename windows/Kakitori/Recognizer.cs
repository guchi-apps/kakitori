using System.Text;
using Whisper.net;

namespace Kakitori;

/// <summary>PC 内の Whisper で文字起こしする。音声は外へ送らない</summary>
internal sealed class Recognizer : IDisposable
{
    // モデルの読み込みは数秒かかるので、最初の1回だけにする
    private WhisperFactory? factory;

    public async Task<string> RecognizeAsync(string modelPath, float[] samples)
    {
        factory ??= WhisperFactory.FromPath(modelPath);
        await using var processor = factory.CreateBuilder()
            .WithLanguage("ja")
            .WithThreads(Math.Max(1, Environment.ProcessorCount / 2))
            .Build();
        var text = new StringBuilder();
        await foreach (var segment in processor.ProcessAsync(samples)) text.Append(segment.Text);
        return text.ToString().Trim();
    }

    public void Dispose() => factory?.Dispose();
}
