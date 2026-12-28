namespace Kakitori;

/// <summary>Claude API のキーを保存・削除する画面。保存済みのキーは表示しない</summary>
internal sealed class SettingsForm : Form
{
    private readonly TextBox key = new() { UseSystemPasswordChar = true, Width = 420 };
    private readonly Label current = new() { AutoSize = true };

    public SettingsForm()
    {
        Text = "kakitori の設定";
        Font = new Font("Yu Gothic UI", 10);
        AutoScaleMode = AutoScaleMode.Dpi;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;

        var save = new Button { Text = "保存", AutoSize = true };
        save.Click += (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(key.Text)) return;
            Settings.ApiKey = key.Text;
            key.Clear();
            Refresh(saved: true);
        };
        var delete = new Button { Text = "キーを削除", AutoSize = true };
        delete.Click += (_, _) =>
        {
            Settings.ApiKey = null;
            Refresh(saved: false);
        };
        var buttons = new FlowLayoutPanel { AutoSize = true };
        buttons.Controls.AddRange([save, delete]);

        var panel = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown, Padding = new Padding(16) };
        panel.Controls.AddRange([
            new Label { Text = "Claude API のキー", AutoSize = true },
            key,
            current,
            buttons,
            new Label
            {
                Text = "キーを保存すると、認識した文字（音声は送りません）を Anthropic へ送って整えます。\n"
                       + "API の利用料がかかります。",
                AutoSize = true,
            },
        ]);
        Controls.Add(panel);
        AcceptButton = save;
        Refresh(saved: Settings.ApiKey is not null);
    }

    private void Refresh(bool saved) =>
        current.Text = saved ? "保存済みです" : "未設定です（認識結果をそのまま入力します）";
}
