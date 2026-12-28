using Kakitori.Core;

namespace Kakitori;

/// <summary>ショートカットキー・Claude API のキー・自動起動の設定。保存済みの API キーは表示しない</summary>
internal sealed class SettingsForm : Form
{
    private readonly TextBox hotkey = new() { ReadOnly = true, Width = 300 };
    private readonly Label hotkeyNote = new() { AutoSize = true, MaximumSize = new Size(420, 0) };
    private readonly TextBox key = new() { UseSystemPasswordChar = true, Width = 420 };
    private readonly Label current = new() { AutoSize = true };
    private readonly Action suspendHotkey;
    private readonly Action resumeHotkey;
    private HotkeyChoice choice;

    public event Action? ApiKeyChanged;

    /// <param name="suspendHotkey">キーを選ぶ間は、今の組み合わせも押せるように登録を外す</param>
    /// <param name="changeHotkey">保存する。登録できないときは理由を返す</param>
    public SettingsForm(HotkeyChoice hotkeyChoice, Action suspendHotkey, Action resumeHotkey,
                        Func<HotkeyChoice, string?> changeHotkey)
    {
        this.suspendHotkey = suspendHotkey;
        this.resumeHotkey = resumeHotkey;
        choice = hotkeyChoice;

        SuspendLayout();
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        Text = "kakitori の設定";
        Font = new Font("Yu Gothic UI", 10);
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;

        const string guide = "欄を選んで、使いたいキーを押してから保存します（Ctrl か Alt を含む組み合わせ）。";
        hotkey.Text = choice.Title;
        hotkey.Enter += (_, _) => suspendHotkey();
        hotkey.Leave += (_, _) => resumeHotkey();
        hotkeyNote.Text = guide;
        var saveHotkey = new Button { Text = "保存", AutoSize = true };
        saveHotkey.Click += (_, _) =>
        {
            var error = changeHotkey(choice);
            hotkeyNote.Text = error ?? $"{choice.Title} を使えるようにしました";
        };
        var hotkeyLine = new FlowLayoutPanel { AutoSize = true, WrapContents = false };
        hotkeyLine.Controls.AddRange([hotkey, saveHotkey]);

        var save = new Button { Text = "保存", AutoSize = true };
        save.Click += (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(key.Text)) return;
            Settings.ApiKey = key.Text;
            key.Clear();
            ShowApiKey(saved: true);
            ApiKeyChanged?.Invoke();
        };
        var delete = new Button { Text = "キーを削除", AutoSize = true };
        delete.Click += (_, _) =>
        {
            Settings.ApiKey = null;
            ShowApiKey(saved: false);
            ApiKeyChanged?.Invoke();
        };
        var buttons = new FlowLayoutPanel { AutoSize = true };
        buttons.Controls.AddRange([save, delete]);

        var startup = new CheckBox
        {
            Text = "Windows の起動時に kakitori を立ち上げる",
            AutoSize = true,
            Checked = Startup.IsEnabled,
            Margin = new Padding(3, 16, 3, 3),
        };
        startup.CheckedChanged += (_, _) => Startup.IsEnabled = startup.Checked;

        var panel = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown, Padding = new Padding(16) };
        panel.Controls.AddRange([
            new Label { Text = "ショートカットキー", AutoSize = true },
            hotkeyLine,
            hotkeyNote,
            new Label { Text = "Claude API のキー", AutoSize = true, Margin = new Padding(3, 16, 3, 3) },
            key,
            current,
            buttons,
            new Label
            {
                Text = "キーを保存すると、認識した文字と単語帳の単語（音声は送りません）を Anthropic へ送って整えます。\n"
                       + "API の利用料がかかります。",
                AutoSize = true,
            },
            startup,
        ]);
        Controls.Add(panel);
        ResumeLayout(false);
        PerformLayout();
        AcceptButton = save;
        // 開いただけでキーの登録が外れないように、最初は API キーの欄を選ぶ
        ActiveControl = key;
        ShowApiKey(saved: Settings.ApiKey is not null);
    }

    public void SelectHotkey() => ActiveControl = hotkey;

    private void ShowApiKey(bool saved) =>
        current.Text = saved ? "保存済みです" : "未設定です（認識結果をそのまま入力します）";

    // ほかの画面へ移る間は、登録を戻す
    protected override void OnDeactivate(EventArgs e)
    {
        base.OnDeactivate(e);
        resumeHotkey();
    }

    protected override void OnActivated(EventArgs e)
    {
        base.OnActivated(e);
        if (ActiveControl == hotkey) suspendHotkey();
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        resumeHotkey();
        base.OnFormClosed(e);
    }

    // Alt を含む組み合わせはメニューの操作に取られるので、ここで受け取る
    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (!hotkey.Focused || (keyData & (Keys.Control | Keys.Alt)) == 0) return base.ProcessCmdKey(ref msg, keyData);
        var pressed = new HotkeyChoice((int)(keyData & Keys.KeyCode),
            (keyData & Keys.Control) != 0, (keyData & Keys.Alt) != 0, (keyData & Keys.Shift) != 0);
        if (pressed.IsValid)
        {
            choice = pressed;
            hotkey.Text = pressed.Title;
        }
        return true;
    }
}
