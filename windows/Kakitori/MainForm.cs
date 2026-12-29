namespace Kakitori;

/// <summary>準備の状況を示す丸の色</summary>
internal enum Light { Ok, Wait, Bad }

/// <summary>版の横に出す、更新の状況</summary>
internal enum UpdateNote { None, Checking, Latest, CheckFailed, Installing, InstallFailed }

/// <summary>
/// 準備の状況・録音ボタン・できた文を出すウィンドウ。閉じてもトレイに残る。
/// 文は画面に出すだけで、ファイルには残さない。
/// </summary>
internal sealed class MainForm : Form
{
    private static readonly Color Yamabuki = Color.FromArgb(0xF8, 0xB5, 0x00);
    private static readonly Color Red = Color.FromArgb(0xD9, 0x33, 0x3F);

    public event Action? RecordClicked;
    public event Action? CopyClicked;
    public event Action? ModelRetryClicked;
    public event Action? HotkeyRetryClicked;
    public event Action? HotkeyChangeClicked;
    public event Action? AIClicked;
    public event Action? UpdateClicked;

    private readonly StatusRow model = new("認識モデル");
    private readonly StatusRow hotkey = new("ショートカットキー");
    private readonly StatusRow ai = new("整える AI");
    private readonly Button modelRetry;
    private readonly Button hotkeyRetry;
    private readonly Label message = Wrapped(Color.FromArgb(0xB3, 0x24, 0x2F));
    private readonly Button record = new()
    {
        Anchor = AnchorStyles.Left | AnchorStyles.Right,
        Height = 48,
        FlatStyle = FlatStyle.Flat,
        Font = new Font("Yu Gothic UI", 13, FontStyle.Bold),
        Margin = new Padding(0, 8, 0, 8),
    };
    private readonly TextBox text = new()
    {
        Anchor = AnchorStyles.Left | AnchorStyles.Right,
        Height = 110,
        Multiline = true,
        ReadOnly = true,
        ScrollBars = ScrollBars.Vertical,
        PlaceholderText = "ここで録音した文が出ます",
        Margin = new Padding(0),
    };
    private readonly Button copy = new() { Text = "コピー", AutoSize = true, Enabled = false, Anchor = AnchorStyles.Right };
    private readonly Label mode = Wrapped(SystemColors.GrayText);
    private readonly Label usage = Wrapped(SystemColors.GrayText);
    private readonly Label version = new() { AutoSize = true, ForeColor = SystemColors.GrayText, Margin = new Padding(0) };
    private readonly Label updateNote = new() { AutoSize = true, Margin = new Padding(0) };
    private readonly Button update = new() { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Anchor = AnchorStyles.Right, Visible = false };

    public MainForm(Icon icon)
    {
        SuspendLayout();
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        Text = "kakitori";
        Icon = icon;
        Font = new Font("Yu Gothic UI", 10);
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;

        modelRetry = model.AddButton("再試行", () => ModelRetryClicked?.Invoke());
        hotkeyRetry = hotkey.AddButton("再登録", () => HotkeyRetryClicked?.Invoke());
        hotkey.AddButton("変更", () => HotkeyChangeClicked?.Invoke());
        ai.AddButton("設定", () => AIClicked?.Invoke());
        record.FlatAppearance.BorderSize = 0;
        record.Click += (_, _) => RecordClicked?.Invoke();
        copy.Click += (_, _) => CopyClicked?.Invoke();

        var under = new TableLayoutPanel { AutoSize = true, Anchor = AnchorStyles.Left | AnchorStyles.Right, ColumnCount = 2, Margin = new Padding(0, 6, 0, 8) };
        under.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        under.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        under.Controls.Add(mode);
        under.Controls.Add(copy);

        update.Click += (_, _) => UpdateClicked?.Invoke();
        var line = new Label { AutoSize = false, Height = 1, Anchor = AnchorStyles.Left | AnchorStyles.Right, BackColor = SystemColors.ControlLight, Margin = new Padding(0, 8, 0, 8) };
        var versionText = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Anchor = AnchorStyles.Left, Margin = new Padding(0) };
        versionText.Controls.AddRange([version, updateNote]);
        var footer = new TableLayoutPanel { AutoSize = true, Anchor = AnchorStyles.Left | AnchorStyles.Right, ColumnCount = 2, Margin = new Padding(0) };
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        footer.Controls.Add(versionText);
        footer.Controls.Add(update);

        var panel = new TableLayoutPanel { AutoSize = true, ColumnCount = 1, Padding = new Padding(16) };
        panel.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 420));
        panel.Controls.AddRange([model, hotkey, ai, message, record, text, under, usage, line, footer]);
        Controls.Add(panel);
        message.Visible = false;
        ResumeLayout(false);
        PerformLayout();
        ActiveControl = record;
        ShowRecordButton("🎙 録音を始める", recording: false, enabled: true);
    }

    public void ShowModel(Light light, string state, bool canRetry = false)
    {
        model.Set(light, state);
        modelRetry.Visible = canRetry;
    }

    public void ShowHotkey(Light light, string state, bool canRetry)
    {
        hotkey.Set(light, state);
        hotkeyRetry.Visible = canRetry;
    }

    public void ShowAI(Light light, string state) => ai.Set(light, state);

    /// <summary>通知は消えると読み返せないので、直近のものを出し続ける。null で消す</summary>
    public void ShowMessage(string? value)
    {
        message.Text = value ?? "";
        message.Visible = value is not null;
    }

    public void ShowRecordButton(string title, bool recording, bool enabled)
    {
        record.Text = title;
        record.Enabled = enabled;
        record.BackColor = recording ? Red : enabled ? Yamabuki : SystemColors.ControlLight;
        record.ForeColor = recording ? Color.White : Color.Black;
    }

    public void ShowResult(string value)
    {
        text.Text = value.ReplaceLineEndings("\r\n");
        copy.Enabled = true;
    }

    public void ShowMode(string title) => mode.Text = $"整え方: {title}（トレイのメニューで変更）";

    public void ShowUsage(string value) => usage.Text = value;

    public void ShowVersion(Version current) => version.Text = $"バージョン {current}";

    /// <summary>インストーラーで入れたときだけ呼ぶ。呼ぶまで更新ボタンは出さない。available は取得まで済んだ新しい版</summary>
    public void ShowUpdate(UpdateNote note, Version? available)
    {
        var busy = note is UpdateNote.Checking or UpdateNote.Installing;
        var ready = available is not null && !busy;
        var failed = note is UpdateNote.CheckFailed or UpdateNote.InstallFailed;
        var value = note switch
        {
            UpdateNote.Checking => "確認しています",
            UpdateNote.Installing => "更新しています",
            UpdateNote.InstallFailed => "更新できませんでした",
            _ when ready => $"{available} があります",
            UpdateNote.Latest => "最新です",
            UpdateNote.CheckFailed => "確認できませんでした",
            _ => null,
        };
        updateNote.Text = value is null ? "" : $"・{value}";
        updateNote.ForeColor = failed ? Color.FromArgb(0xB3, 0x24, 0x2F) : ready ? SystemColors.ControlText : SystemColors.GrayText;
        update.Text = ready ? "更新する" : "更新を確認";
        update.Enabled = !busy;
        update.FlatStyle = ready ? FlatStyle.Flat : FlatStyle.Standard;
        update.FlatAppearance.BorderSize = 0;
        if (ready) update.BackColor = Yamabuki;
        else
        {
            update.ResetBackColor();
            update.UseVisualStyleBackColor = true;
        }
        update.Visible = true;
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        // 閉じるボタンでは終了せず、隠すだけ。Windows の終了は妨げない
        if (e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            Hide();
        }
        base.OnFormClosing(e);
    }

    private static Label Wrapped(Color color) => new()
    {
        AutoSize = true,
        Anchor = AnchorStyles.Left | AnchorStyles.Right,
        ForeColor = color,
        Margin = new Padding(0, 3, 0, 3),
    };

    /// <summary>丸・項目名・状態・ボタンの1行</summary>
    private sealed class StatusRow : TableLayoutPanel
    {
        private readonly Label dot = new() { Text = "●", AutoSize = true, Anchor = AnchorStyles.Left };
        private readonly Label state = Wrapped(SystemColors.ControlText);
        private readonly FlowLayoutPanel buttons = new()
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            WrapContents = false,
            Anchor = AnchorStyles.Right,
            Margin = new Padding(0),
        };

        public StatusRow(string name)
        {
            AutoSize = true;
            Anchor = AnchorStyles.Left | AnchorStyles.Right;
            ColumnCount = 4;
            Margin = new Padding(0, 2, 0, 2);
            ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 130));
            ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            Controls.Add(dot);
            Controls.Add(new Label { Text = name, AutoSize = true, Anchor = AnchorStyles.Left });
            Controls.Add(state);
            Controls.Add(buttons);
        }

        public Button AddButton(string title, Action clicked)
        {
            var button = new Button { Text = title, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink };
            button.Click += (_, _) => clicked();
            buttons.Controls.Add(button);
            return button;
        }

        public void Set(Light light, string value)
        {
            dot.ForeColor = light switch
            {
                Light.Ok => Color.FromArgb(0x2E, 0x8B, 0x57),
                Light.Wait => Yamabuki,
                _ => Red,
            };
            state.ForeColor = light == Light.Bad ? Color.FromArgb(0xB3, 0x24, 0x2F) : SystemColors.ControlText;
            state.Text = value;
        }
    }
}
