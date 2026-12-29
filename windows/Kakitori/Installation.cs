using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Kakitori;

/// <summary>インストーラーで入れた kakitori の版と、入れ替えの実行</summary>
internal static class Installation
{
    /// <summary>kakitori.iss の AppId</summary>
    private const string UninstallKey =
        @"Software\Microsoft\Windows\CurrentVersion\Uninstall\{6E1B7C52-3D0A-4F6B-9A37-58C2D4E9F013}_is1";

    /// <summary>更新の後の起動。ウィンドウを開かず、トレイにだけ出す（kakitori.iss が付ける）</summary>
    public const string BackgroundArgument = "--background";

    public static Version Version
    {
        get
        {
            var version = typeof(Installation).Assembly.GetName().Version!;
            return new Version(version.Major, version.Minor, version.Build);
        }
    }

    /// <summary>インストーラーで入れた場所から動いているか。展開しただけのものは、入れ替えても別の場所に入るので更新しない</summary>
    public static bool IsInstalled
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(UninstallKey);
            return key?.GetValue("InstallLocation") is string location
                   && Trim(location).Equals(Trim(AppContext.BaseDirectory), StringComparison.OrdinalIgnoreCase);

            static string Trim(string path) => path.TrimEnd('\\');
        }
    }

    /// <summary>画面を出さずに入れ替える。うまく進むと、途中でインストーラーがこのアプリを終わらせ、入れ替えた後に起動し直す</summary>
    /// <param name="showWindow">起動し直すときに、ウィンドウも開く</param>
    public static Process Update(string setup, bool showWindow) => Process.Start(new ProcessStartInfo(setup)
    {
        UseShellExecute = false,
        ArgumentList = { "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", showWindow ? "/RELAUNCH=2" : "/RELAUNCH=1" },
    })!;

    /// <summary>キーボードとマウスに触っていない時間</summary>
    public static TimeSpan UserIdle
    {
        get
        {
            var info = new LastInput { Size = (uint)Marshal.SizeOf<LastInput>() };
            return GetLastInputInfo(ref info)
                ? TimeSpan.FromMilliseconds(unchecked((uint)Environment.TickCount - info.Time)) : TimeSpan.Zero;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LastInput
    {
        public uint Size;
        public uint Time;
    }

    [DllImport("user32.dll")] private static extern bool GetLastInputInfo(ref LastInput info);
}
