namespace Kakitori;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        // 2つ起動するとショートカットキーの登録に失敗するので、後から起動した方は終える
        using var mutex = new Mutex(initiallyOwned: true, "kakitori-single-instance", out var first);
        if (!first) return;
        ApplicationConfiguration.Initialize();
        Application.Run(new TrayApp());
    }
}
