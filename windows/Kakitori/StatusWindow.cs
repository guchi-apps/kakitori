using System.Diagnostics;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using Kakitori.Core;

namespace Kakitori;

/// <summary>
/// 録音や処理の状態を画面の下に出す。入力先のカーソルを奪わないように、前面にしない。
/// 丸い角と影、うっすら透ける見た目は、画素ごとの透明度を持つウィンドウに自分で描く。
/// 透けは、出した瞬間の後ろの画面をぼかしたもの（メモリにだけ持ち、閉じると捨てる）。
/// </summary>
internal sealed class StatusWindow : Form
{
    // 大きさは 96 DPI のときの値
    private const int CardWidth = 520, HeadHeight = 44, TextHeight = 102, Edge = 8, Gap = 4;
    private const int Shadow = 32, BottomSpace = 24, LineHeight = 26, Lines = 3, Bars = 14;

    private static readonly Color Ink = Color.FromArgb(0x22, 0x22, 0x22);
    private static readonly Color Sub = Color.FromArgb(0x70, 0x70, 0x70);

    private readonly System.Windows.Forms.Timer frame = new() { Interval = 66 };
    private readonly Stopwatch clock = new();
    private readonly float[] levels = new float[Bars];
    private readonly Dictionary<string, float> widths = [];
    private Font? titleFont, smallFont, textFont;
    private Bitmap? canvas, backdrop;
    private float scale = 1;
    private Rectangle bounds;
    private Func<float>? level;
    private string title = "", note = "", transcript = "";
    private IReadOnlyList<string> lines = [];
    private bool showText;

    public StatusWindow()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.None;
        frame.Tick += (_, _) => Render();
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            const int topmost = 0x8, toolWindow = 0x80, layered = 0x80000, noActivate = 0x08000000;
            var parameters = base.CreateParams;
            parameters.ExStyle |= topmost | toolWindow | layered | noActivate;
            return parameters;
        }
    }

    /// <summary>話している間の文字起こし</summary>
    public void ShowTranscript(string text)
    {
        if (text == transcript) return;
        transcript = text;
        Wrap();
        if (Visible) Render();
    }

    /// <param name="withText">下に文字起こしの欄を出すか</param>
    public void ShowRecording(string hint, Func<float> levelSource, bool withText)
    {
        Dismiss();
        (title, note, level, showText) = ("録音中", hint, levelSource, withText);
        clock.Restart();
        Open();
    }

    public void ShowWorking(string text, string detail = "")
    {
        (title, note, level) = (text, detail, null);
        if (Visible) Render();
        else Open();
    }

    public void Dismiss()
    {
        frame.Stop();
        Hide();
        transcript = "";
        lines = [];
        showText = false;
        Array.Clear(levels);
        backdrop?.Dispose();
        backdrop = null;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            frame.Dispose();
            backdrop?.Dispose();
            canvas?.Dispose();
            titleFont?.Dispose();
            smallFont?.Dispose();
            textFont?.Dispose();
        }
        base.Dispose(disposing);
    }

    private int Px(float value) => (int)Math.Round(value * scale);

    /// <summary>出す場所と大きさを決め、後ろの画面を写してから表示する</summary>
    private void Open()
    {
        var cursor = Cursor.Position;
        var next = DpiAt(cursor) / 96f;
        if (next != scale || titleFont is null)
        {
            scale = next;
            titleFont?.Dispose();
            smallFont?.Dispose();
            textFont?.Dispose();
            titleFont = new Font("Yu Gothic UI", Px(15), FontStyle.Bold, GraphicsUnit.Pixel);
            smallFont = new Font("Yu Gothic UI", Px(12.5f), GraphicsUnit.Pixel);
            textFont = new Font("Yu Gothic UI", Px(15), GraphicsUnit.Pixel);
            widths.Clear();
        }

        var height = Edge * 2 + HeadHeight + (showText ? Gap + TextHeight : 0);
        var area = Screen.FromPoint(cursor).WorkingArea;
        var card = new Rectangle(area.Left + (area.Width - Px(CardWidth)) / 2, area.Bottom - Px(height + BottomSpace),
                                 Px(CardWidth), Px(height));
        bounds = Rectangle.Inflate(card, Px(Shadow), Px(Shadow));
        backdrop?.Dispose();
        backdrop = Frost(card);
        canvas?.Dispose();
        canvas = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format32bppPArgb);
        Wrap();

        Bounds = bounds;
        Render();
        Show();
        frame.Start();
    }

    /// <summary>後ろの画面を小さく縮めてから戻してぼかし、色を抜いて白を重ねる</summary>
    private Bitmap Frost(Rectangle card)
    {
        var result = new Bitmap(card.Width, card.Height, PixelFormat.Format32bppPArgb);
        using var graphics = Graphics.FromImage(result);
        graphics.Clear(Color.FromArgb(0xEC, 0xEC, 0xEE));
        try
        {
            using var screen = new Bitmap(card.Width, card.Height);
            using (var capture = Graphics.FromImage(screen)) capture.CopyFromScreen(card.Location, Point.Empty, card.Size);
            using var small = new Bitmap(Math.Max(1, card.Width / Px(14)), Math.Max(1, card.Height / Px(14)));
            using (var shrink = Graphics.FromImage(small))
            {
                shrink.InterpolationMode = InterpolationMode.HighQualityBilinear;
                shrink.DrawImage(screen, 0, 0, small.Width, small.Height);
            }
            const float r = 0.3f * 0.6f, g = 0.59f * 0.6f, b = 0.11f * 0.6f;
            using var attributes = new ImageAttributes();
            attributes.SetColorMatrix(new ColorMatrix(
            [
                [r + 0.4f, r, r, 0, 0],
                [g, g + 0.4f, g, 0, 0],
                [b, b, b + 0.4f, 0, 0],
                [0, 0, 0, 1, 0],
                [0, 0, 0, 0, 1],
            ]));
            // 端が暗くならないように、外側は折り返して読む
            attributes.SetWrapMode(WrapMode.TileFlipXY);
            graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
            graphics.DrawImage(small, new Rectangle(Point.Empty, card.Size), 0, 0, small.Width, small.Height,
                               GraphicsUnit.Pixel, attributes);
        }
        catch (ExternalException)
        {
            // 画面を写せないときは、透けない単色にする
        }
        using var tint = new SolidBrush(Color.FromArgb(0xC4, 0xF6, 0xF6, 0xF7));
        graphics.FillRectangle(tint, 0, 0, card.Width, card.Height);
        return result;
    }

    private void Wrap()
    {
        if (textFont is null) return;
        using var measure = Graphics.FromHwnd(IntPtr.Zero);
        using var format = TextFormat();
        lines = TextWrap.LastLines(transcript, Px(CardWidth - Edge * 2 - 32), element =>
        {
            if (!widths.TryGetValue(element, out var width))
                widths[element] = width = measure.MeasureString(element, textFont, PointF.Empty, format).Width;
            return width;
        }, Lines);
    }

    private static StringFormat TextFormat()
    {
        var format = new StringFormat(StringFormat.GenericTypographic);
        format.FormatFlags |= StringFormatFlags.MeasureTrailingSpaces | StringFormatFlags.NoWrap;
        return format;
    }

    private void Render()
    {
        if (canvas is null || backdrop is null) return;
        using (var graphics = Graphics.FromImage(canvas))
        {
            graphics.Clear(Color.Transparent);
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            graphics.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            var card = new RectangleF(Px(Shadow), Px(Shadow), backdrop.Width, backdrop.Height);
            DrawCard(graphics, card);
            DrawHead(graphics, card.X + Px(Edge + 12), card.Y + Px(Edge) + Px(HeadHeight) / 2f, card.Right - Px(Edge + 12));
            if (showText) DrawText(graphics, new RectangleF(card.X + Px(Edge), card.Y + Px(Edge + HeadHeight + Gap),
                                                             card.Width - Px(Edge * 2), Px(TextHeight)));
        }
        Present(canvas);
    }

    private void DrawCard(Graphics graphics, RectangleF card)
    {
        using (var shadow = new SolidBrush(Color.FromArgb(4, 0, 0, 0)))
        {
            for (var spread = Px(22); spread > 0; spread -= Math.Max(1, Px(2)))
            {
                var around = RectangleF.Inflate(card, spread, spread);
                around.Offset(0, Px(8));
                using var path = Rounded(around, Px(26) + spread);
                graphics.FillPath(shadow, path);
            }
        }
        using var shape = Rounded(card, Px(26));
        using var glass = new TextureBrush(backdrop!, WrapMode.TileFlipXY);
        glass.TranslateTransform(card.X, card.Y);
        graphics.FillPath(glass, shape);

        using var outline = new Pen(Color.FromArgb(0x26, 0, 0, 0), 1);
        graphics.DrawPath(outline, shape);
        using var inner = Rounded(RectangleF.Inflate(card, -1.5f, -1.5f), Px(26) - 1.5f);
        using var shine = new Pen(Color.FromArgb(0xC0, 255, 255, 255), 1);
        graphics.DrawPath(shine, inner);
    }

    private void DrawHead(Graphics graphics, float left, float middle, float right)
    {
        var seconds = clock.Elapsed.TotalSeconds;
        var mark = new RectangleF(left, middle - Px(5), Px(10), Px(10));
        if (level is not null)
        {
            var alpha = (int)(165 + 90 * Math.Cos(seconds * 4.5));
            using var dot = new SolidBrush(Color.FromArgb(alpha, Ink));
            graphics.FillEllipse(dot, mark);
        }
        else
        {
            mark.Inflate(Px(1), Px(1));
            using var track = new Pen(Color.FromArgb(0x28, 0, 0, 0), Px(2));
            using var arc = new Pen(Ink, Px(2));
            graphics.DrawEllipse(track, mark);
            graphics.DrawArc(arc, mark, (float)(seconds * 450 % 360), 90);
        }

        using var format = TextFormat();
        using var ink = new SolidBrush(Ink);
        using var sub = new SolidBrush(Sub);
        var x = left + Px(20);
        x += Draw(graphics, title, titleFont!, ink, x, middle, format) + Px(10);

        if (level is null)
        {
            Draw(graphics, note, smallFont!, sub, x, middle, format);
            return;
        }
        var elapsed = $"{(int)clock.Elapsed.TotalMinutes}:{clock.Elapsed.Seconds:00}";
        x += Draw(graphics, elapsed, smallFont!, sub, x, middle, format) + Px(10);

        // 右から左へ流れる波。声が届いていないと平らなままになる
        Array.Copy(levels, 1, levels, 0, levels.Length - 1);
        levels[^1] = level();
        using var bar = new SolidBrush(Color.FromArgb(0x55, 0x55, 0x55));
        for (var i = 0; i < levels.Length; i++)
        {
            var height = Px(4) + Px(18) * MathF.Min(1, MathF.Sqrt(levels[i] / 0.15f));
            using var path = Rounded(new RectangleF(x + Px(6) * i, middle - height / 2, Px(3), height), Px(1.5f));
            graphics.FillPath(bar, path);
        }
        var width = graphics.MeasureString(note, smallFont!, PointF.Empty, format).Width;
        Draw(graphics, note, smallFont!, sub, right - width, middle, format);
    }

    /// <summary>縦の中心を合わせて描き、幅を返す</summary>
    private static float Draw(Graphics graphics, string text, Font font, Brush brush, float x, float middle,
                              StringFormat format)
    {
        graphics.DrawString(text, font, brush, x, middle - font.GetHeight(graphics) / 2, format);
        return graphics.MeasureString(text, font, PointF.Empty, format).Width;
    }

    private void DrawText(Graphics graphics, RectangleF box)
    {
        using (var path = Rounded(box, Px(18)))
        using (var fill = new SolidBrush(Color.FromArgb(0xB8, 255, 255, 255)))
            graphics.FillPath(fill, path);

        using var format = TextFormat();
        var x = box.X + Px(16);
        var top = box.Y + Px(12);
        if (lines.Count == 0)
        {
            if (level is null) return;
            using var faint = new SolidBrush(Color.FromArgb(0x8A, 0x8A, 0x8A));
            Draw(graphics, "話すと、ここに文字が出ます", textFont!, faint, x, top + Px(LineHeight) / 2f, format);
            return;
        }
        using var brush = new SolidBrush(level is null ? Sub : Ink);
        // 下の行から詰める
        for (var i = 0; i < lines.Count; i++)
        {
            var row = Lines - lines.Count + i;
            Draw(graphics, lines[i], textFont!, brush, x, top + Px(LineHeight) * (row + 0.5f), format);
        }
    }

    private static GraphicsPath Rounded(RectangleF area, float radius)
    {
        var path = new GraphicsPath();
        var size = Math.Max(1, Math.Min(radius * 2, Math.Min(area.Width, area.Height)));
        path.AddArc(area.X, area.Y, size, size, 180, 90);
        path.AddArc(area.Right - size, area.Y, size, size, 270, 90);
        path.AddArc(area.Right - size, area.Bottom - size, size, size, 0, 90);
        path.AddArc(area.X, area.Bottom - size, size, size, 90, 90);
        path.CloseFigure();
        return path;
    }

    /// <summary>画素ごとの透明度を持つ絵を、ウィンドウの中身にする</summary>
    private void Present(Bitmap bitmap)
    {
        var screen = GetDC(IntPtr.Zero);
        var memory = CreateCompatibleDC(screen);
        var handle = IntPtr.Zero;
        var previous = IntPtr.Zero;
        try
        {
            handle = bitmap.GetHbitmap(Color.FromArgb(0));
            previous = SelectObject(memory, handle);
            var position = bounds.Location;
            var size = bitmap.Size;
            var source = Point.Empty;
            var blend = new Blend { SourceConstantAlpha = 255, AlphaFormat = 1 /* AC_SRC_ALPHA */ };
            UpdateLayeredWindow(Handle, screen, ref position, ref size, memory, ref source, 0, ref blend, 2 /* ULW_ALPHA */);
        }
        finally
        {
            if (handle != IntPtr.Zero)
            {
                SelectObject(memory, previous);
                DeleteObject(handle);
            }
            DeleteDC(memory);
            _ = ReleaseDC(IntPtr.Zero, screen);
        }
    }

    private static uint DpiAt(Point point)
    {
        var monitor = MonitorFromPoint(point, 2 /* MONITOR_DEFAULTTONEAREST */);
        return GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 ? dpi : 96;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Blend
    {
        public byte Operation, Flags, SourceConstantAlpha, AlphaFormat;
    }

    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromPoint(Point point, uint flags);
    [DllImport("user32.dll")]
    private static extern bool UpdateLayeredWindow(IntPtr window, IntPtr screen, ref Point position, ref Size size,
        IntPtr source, ref Point sourcePosition, int colorKey, ref Blend blend, int flags);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr item);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr item);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
}
