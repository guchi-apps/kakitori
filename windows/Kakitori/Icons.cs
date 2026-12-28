using System.Drawing.Drawing2D;

namespace Kakitori;

/// <summary>トレイのアイコン。画像ファイルは持たず、色の丸を描く</summary>
internal static class Icons
{
    public static Icon Circle(Color color)
    {
        using var bitmap = new Bitmap(32, 32);
        using (var graphics = Graphics.FromImage(bitmap))
        using (var brush = new SolidBrush(color))
        {
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            graphics.FillEllipse(brush, 2, 2, 28, 28);
        }
        // 起動中に2つ作るだけなので、ハンドルはプロセスの終了で解放する
        return Icon.FromHandle(bitmap.GetHicon());
    }
}
