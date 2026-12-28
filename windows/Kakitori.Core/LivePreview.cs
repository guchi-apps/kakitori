using System.Text;

namespace Kakitori.Core;

/// <summary>
/// 録音中に、そこまでの文字起こしを作る。Whisper は逐次認識ができないので、話の切れ目で確定させて、
/// まだ確定していない部分だけを認識し直す。画面に出すだけで、貼り付ける文は止めた後に全体から作り直す。
/// </summary>
public sealed class LivePreview(Func<float[], CancellationToken, Task<string>> recognize)
{
    private const int Window = Audio.SampleRate / 10;
    /// <summary>これより短い音声は、Whisper が認識しない</summary>
    private const int MinimumSamples = Audio.SampleRate;
    /// <summary>切れ目とみなす無音の長さ（0.1秒の区間の数）</summary>
    private const int PauseWindows = 5;
    /// <summary>切れ目が無くても、ここまで伸びたら区切る。認識し直す時間が伸び続けないようにする</summary>
    private const int MaximumSamples = Audio.SampleRate * 15;

    private readonly StringBuilder committed = new();

    /// <summary>確定した音声の長さ。次の <see cref="UpdateAsync"/> には、ここから先を渡す</summary>
    public int Position { get; private set; }

    public async Task<string> UpdateAsync(float[] tail, CancellationToken token)
    {
        var cut = FindCut(tail);
        if (cut > 0)
        {
            var text = await RecognizeAsync(tail[..cut], token);
            committed.Append(text);
            Position += cut;
            tail = tail[cut..];
        }
        return committed + await RecognizeAsync(tail, token);
    }

    private async Task<string> RecognizeAsync(float[] samples, CancellationToken token)
    {
        // 無音を認識にかけると、話していない文が作られる
        if (samples.Length < MinimumSamples || !Audio.HasSpeech(samples)) return "";
        var text = await recognize(samples, token);
        token.ThrowIfCancellationRequested();
        return text;
    }

    /// <summary>確定させる長さ。確定させないときは 0</summary>
    private static int FindCut(float[] tail)
    {
        var windows = tail.Length / Window;
        var quiet = 0;
        var cut = 0;
        for (var i = 0; i < windows; i++)
        {
            quiet = Audio.IsSilent(tail.AsSpan(i * Window, Window)) ? quiet + 1 : 0;
            // 無音の真ん中で切る。話し始めと話し終わりの音を削らない
            var middle = (i + 1 - quiet / 2) * Window;
            if (quiet >= PauseWindows && middle >= MinimumSamples) cut = middle;
        }
        if (cut > 0 || tail.Length <= MaximumSamples) return cut;

        // 切れ目が無いときは、区切る長さの手前3秒で一番静かなところ
        var quietest = double.MaxValue;
        for (var start = MaximumSamples - Audio.SampleRate * 3; start + Window <= MaximumSamples; start += Window)
        {
            var level = Audio.Level(tail.AsSpan(start, Window));
            if (level >= quietest) continue;
            quietest = level;
            cut = start + Window / 2;
        }
        return cut;
    }
}
