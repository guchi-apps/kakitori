namespace Kakitori;

/// <summary>録音や処理の状態を画面の下に出す。入力先のカーソルを奪わないように、前面にしない</summary>
internal sealed class StatusWindow : Form
{
    private const int Bars = 12;

    private readonly Label label = new()
    {
        Dock = DockStyle.Fill,
        TextAlign = ContentAlignment.MiddleCenter,
        ForeColor = Color.White,
    };
    private readonly Label dot = new()
    {
        Dock = DockStyle.Left,
        Width = 36,
        Text = "●",
        TextAlign = ContentAlignment.MiddleRight,
        ForeColor = Color.FromArgb(0xD9, 0x33, 0x3F),
        Visible = false,
    };
    private readonly Panel meter = new() { Dock = DockStyle.Right, Width = 120, Visible = false };
    private float level;

    public StatusWindow()
    {
        SuspendLayout();
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(0x20, 0x20, 0x20);
        Font = new Font("Yu Gothic UI", 11);
        ClientSize = new Size(360, 44);
        meter.Paint += PaintMeter;
        // 後から足したものほど、先に端へ寄せられる
        Controls.AddRange([label, dot, meter]);
        ResumeLayout(false);
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            const int topmost = 0x8, toolWindow = 0x80, noActivate = 0x08000000;
            var parameters = base.CreateParams;
            parameters.ExStyle |= topmost | toolWindow | noActivate;
            return parameters;
        }
    }

    public void Display(string text) => Present(text, recording: false);

    /// <summary>録音中の時間と声の大きさを出す。録音中は繰り返し呼ぶ</summary>
    public void DisplayRecording(string elapsed, float value)
    {
        level = value;
        Present($"録音中  {elapsed}", recording: true);
        meter.Invalidate();
    }

    private void Present(string text, bool recording)
    {
        label.Text = text;
        dot.Visible = meter.Visible = recording;
        // 出ている間は動かさない（カーソルを追って別の画面へ飛ばないように）
        if (Visible) return;
        var area = Screen.FromPoint(Cursor.Position).WorkingArea;
        Location = new Point(area.Left + (area.Width - Width) / 2, area.Bottom - Height - 24);
        Show();
    }

    private void PaintMeter(object? sender, PaintEventArgs e)
    {
        var step = meter.Width / (Bars + 1);
        var height = meter.Height * 2 / 5;
        var lit = (int)Math.Round(level * Bars);
        using var on = new SolidBrush(Color.FromArgb(0xF8, 0xB5, 0x00));
        using var off = new SolidBrush(Color.FromArgb(0x4A, 0x4A, 0x4A));
        for (var i = 0; i < Bars; i++)
            e.Graphics.FillRectangle(i < lit ? on : off, i * step, (meter.Height - height) / 2, step * 3 / 5, height);
    }
}
