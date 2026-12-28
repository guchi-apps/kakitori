namespace Kakitori.Core;

/// <summary>
/// GPU を使うかの設定と、使っている途中の印。
/// ドライバーの中で落ちると例外として受け取れないので、印が残っていたら次の起動から CPU に戻す。
/// </summary>
public sealed class GpuGuard(string directory)
{
    private string OffPath => Path.Combine(directory, "gpu-off");
    private string RunningPath => Path.Combine(directory, "gpu-running");

    public bool Enabled
    {
        get => !File.Exists(OffPath);
        set
        {
            Directory.CreateDirectory(directory);
            if (value) File.Delete(OffPath);
            else File.WriteAllText(OffPath, "");
        }
    }

    /// <summary>前回 GPU を使っている途中で終わっていたら、GPU をオフにして true を返す。起動時に1回だけ呼ぶ</summary>
    public bool DisableAfterCrash()
    {
        if (!File.Exists(RunningPath)) return false;
        Enabled = false;
        End();
        return true;
    }

    public void Begin()
    {
        Directory.CreateDirectory(directory);
        // PC ごと止まっても残るように、すぐディスクへ書く
        using var file = new FileStream(RunningPath, FileMode.Create);
        file.WriteByte((byte)'1');
        file.Flush(flushToDisk: true);
    }

    public void End()
    {
        if (Directory.Exists(directory)) File.Delete(RunningPath);
    }
}
