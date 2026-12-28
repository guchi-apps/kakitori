namespace Kakitori;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        // 2つ起動するとショートカットキーの登録に失敗するので、後から起動した方は終える
        using var mutex = new Mutex(initiallyOwned: true, "kakitori-single-instance", out var first);
        if (!first) return;
        // インストーラーが、更新とアンインストールの前に終了を頼む合図（kakitori.iss）
        using var quit = new EventWaitHandle(false, EventResetMode.AutoReset, "kakitori-quit");
        ApplicationConfiguration.Initialize();
        var app = new TrayApp();
        // 画面の部品を作った後なので、画面のスレッドへ渡す手段がある
        var ui = SynchronizationContext.Current!;
        ThreadPool.RegisterWaitForSingleObject(
            quit, (_, _) => ui.Post(_ => app.ExitThread(), null), null, Timeout.Infinite, executeOnlyOnce: true);
        Application.Run(app);
    }
}
