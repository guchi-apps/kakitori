namespace Kakitori;

/// <summary>録音や処理の状態を画面の下に出す。入力先のカーソルを奪わないように、前面にしない</summary>
internal sealed class StatusWindow : Form
{
    private readonly Label label = new()
    {
        Dock = DockStyle.Fill,
        TextAlign = ContentAlignment.MiddleCenter,
        ForeColor = Color.White,
    };

    public StatusWindow()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(0x20, 0x20, 0x20);
        Font = new Font("Yu Gothic UI", 11);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(320, 44);
        Controls.Add(label);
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

    public void Display(string text)
    {
        label.Text = text;
        var area = Screen.FromPoint(Cursor.Position).WorkingArea;
        Location = new Point(area.Left + (area.Width - Width) / 2, area.Bottom - Height - 24);
        if (!Visible) Show();
    }
}
