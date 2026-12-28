using System.Globalization;

namespace Kakitori.Core;

/// <summary>工程ごとの時間の記録。認識結果と整形結果は書かない</summary>
public sealed class TimingLog(string path)
{
    private const int MaximumLines = 500;

    public static string Seconds(TimeSpan time) => time.TotalSeconds.ToString("0.0", CultureInfo.InvariantCulture) + "秒";

    public void Add(string step, string device, TimeSpan time, TimeSpan? audio = null)
    {
        var length = audio is { } value ? $"\t録音 {Seconds(value)}" : "";
        var now = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var lines = File.Exists(path) ? File.ReadAllLines(path) : [];
            File.WriteAllLines(path, lines.TakeLast(MaximumLines - 1).Append($"{now}\t{step}\t{device}\t{Seconds(time)}{length}"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // 記録できなくても、文の入力は続ける
        }
    }
}
