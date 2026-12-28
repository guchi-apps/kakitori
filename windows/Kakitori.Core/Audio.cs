namespace Kakitori.Core;

/// <summary>録音は 16 kHz・モノラル・16 bit。Whisper へは -1〜1 の値で渡す</summary>
public static class Audio
{
    public const int SampleRate = 16000;
    /// <summary>これより短い録音は、押し間違いとして認識しない</summary>
    private const int MinimumSamples = SampleRate * 3 / 10;
    /// <summary>0.1秒の区間の音量がこれを超えなければ、声が無いとみなす。値は仮で、実機では未確認</summary>
    private const double SilenceLevel = 0.005;

    public static float[] ToSamples(ReadOnlySpan<byte> pcm)
    {
        var samples = new float[pcm.Length / 2];
        for (var i = 0; i < samples.Length; i++)
            samples[i] = (short)(pcm[i * 2] | pcm[i * 2 + 1] << 8) / 32768f;
        return samples;
    }

    /// <summary>画面の目盛りに使う声の大きさ。-50 dB 以下を 0、-10 dB 以上を 1 とする</summary>
    public static float Level(ReadOnlySpan<byte> pcm)
    {
        var samples = ToSamples(pcm);
        if (samples.Length == 0) return 0;
        var sum = 0.0;
        foreach (var sample in samples) sum += sample * sample;
        var decibels = 10 * Math.Log10(sum / samples.Length);
        return (float)Math.Clamp((decibels + 50) / 40, 0, 1);
    }

    /// <summary>無音を認識にかけると、話していない文が作られるので、先に調べる</summary>
    public static bool HasSpeech(ReadOnlySpan<float> samples)
    {
        if (samples.Length < MinimumSamples) return false;
        const int window = SampleRate / 10;
        for (var start = 0; start + window <= samples.Length; start += window)
            if (!IsSilent(samples.Slice(start, window))) return true;
        return false;
    }

    public static bool IsSilent(ReadOnlySpan<float> samples) => Level(samples) <= SilenceLevel;

    /// <summary>音量（二乗平均の平方根）</summary>
    public static double Level(ReadOnlySpan<float> samples)
    {
        if (samples.IsEmpty) return 0;
        var sum = 0.0;
        foreach (var sample in samples) sum += sample * sample;
        return Math.Sqrt(sum / samples.Length);
    }
}
