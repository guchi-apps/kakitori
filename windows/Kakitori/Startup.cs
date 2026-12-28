using Microsoft.Win32;

namespace Kakitori;

/// <summary>Windows の起動時に立ち上げる登録。インストーラー（kakitori.iss）も同じ値を書く</summary>
internal static class Startup
{
    private const string Name = "kakitori";
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    /// <summary>Windows の設定の「スタートアップ」でオフにすると、ここに印が付く（先頭のバイトが奇数）</summary>
    private const string ApprovedKey = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";

    private static string Command => $"\"{Environment.ProcessPath}\"";

    public static bool IsEnabled
    {
        get
        {
            using var run = Registry.CurrentUser.OpenSubKey(RunKey);
            // 別の場所の kakitori が登録されているときは、オンにすると今の場所に置き換わる
            if (!Command.Equals(run?.GetValue(Name) as string, StringComparison.OrdinalIgnoreCase)) return false;
            using var approved = Registry.CurrentUser.OpenSubKey(ApprovedKey);
            return approved?.GetValue(Name) is not byte[] { Length: > 0 } state || state[0] % 2 == 0;
        }
        set
        {
            using var run = Registry.CurrentUser.CreateSubKey(RunKey);
            if (!value)
            {
                run.DeleteValue(Name, throwOnMissingValue: false);
                return;
            }
            run.SetValue(Name, Command);
            using var approved = Registry.CurrentUser.OpenSubKey(ApprovedKey, writable: true);
            approved?.DeleteValue(Name, throwOnMissingValue: false);
        }
    }
}
