using System.Runtime.InteropServices;

namespace Kakitori;

internal static class Program
{
    [STAThread]
    private static void Main(string[] arguments)
    {
        // 2つ起動するとショートカットキーの登録に失敗するので、後から起動した方は終える
        using var mutex = new Mutex(initiallyOwned: true, "kakitori-single-instance", out var first);
        if (!first)
        {
            // 動いている方のウィンドウを開く。前面に出る権利は、後から起動した方にあるので譲る
            if (EventWaitHandle.TryOpenExisting("kakitori-show", out var running))
            {
                using (running)
                {
                    AllowSetForegroundWindow(-1);
                    running.Set();
                }
            }
            return;
        }
        using var show = new EventWaitHandle(false, EventResetMode.AutoReset, "kakitori-show");
        // インストーラーが、更新とアンインストールの前に終了を頼む合図（kakitori.iss）
        using var quit = new EventWaitHandle(false, EventResetMode.AutoReset, "kakitori-quit");
        ApplicationConfiguration.Initialize();
        var app = new TrayApp(background: arguments.Contains(Installation.BackgroundArgument));
        // 画面の部品を作った後なので、画面のスレッドへ渡す手段がある
        var ui = SynchronizationContext.Current!;
        ThreadPool.RegisterWaitForSingleObject(
            quit, (_, _) => ui.Post(_ => app.ExitThread(), null), null, Timeout.Infinite, executeOnlyOnce: true);
        ThreadPool.RegisterWaitForSingleObject(
            show, (_, _) => ui.Post(_ => app.ShowMain(), null), null, Timeout.Infinite, executeOnlyOnce: false);
        Application.Run(app);
    }

    [DllImport("user32.dll")] private static extern bool AllowSetForegroundWindow(int process);
}
