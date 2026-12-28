using Kakitori.Core;

namespace Kakitori;

/// <summary>選んだ文への指示の結果。直した文は「置き換える」を押すまで反映しない。内容はどこにも保存しない</summary>
internal sealed class EditForm : Form
{
    public event Action<EditForm>? ReplaceClicked;

    public EditForm(string instruction, EditResult result)
    {
        var isAnswer = result.Kind == EditKind.Answer;
        Text = isAnswer ? "kakitori: 質問への答え" : "kakitori: 直した文";
        Font = new Font("Yu Gothic UI", 10);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(560, 320);
        MinimumSize = new Size(400, 240);
        StartPosition = FormStartPosition.CenterScreen;

        var asked = new Label
        {
            Text = $"話した内容: {instruction.ReplaceLineEndings(" ")}",
            AutoEllipsis = true,
            Dock = DockStyle.Fill,
            Height = 28,
        };
        var text = new TextBox
        {
            Text = (result.Text.Length > 0 ? result.Text : "（選んだ文をすべて消します）").ReplaceLineEndings(),
            Multiline = true,
            ReadOnly = true,
            ScrollBars = ScrollBars.Vertical,
            Dock = DockStyle.Fill,
        };
        var replace = new Button { Text = "置き換える", AutoSize = true, Visible = !isAnswer };
        replace.Click += (_, _) => ReplaceClicked?.Invoke(this);
        var copy = new Button { Text = "コピー", AutoSize = true, Enabled = result.Text.Length > 0 };
        copy.Click += (_, _) => Paster.Copy(result.Text);
        var close = new Button { Text = "閉じる", AutoSize = true };
        close.Click += (_, _) => Close();

        var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill };
        buttons.Controls.AddRange([replace, copy, close]);
        var panel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(12) };
        panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        panel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        panel.Controls.AddRange([asked, text, buttons]);
        Controls.Add(panel);
        CancelButton = close;
        ActiveControl = isAnswer ? close : replace;
    }

    // 選んだ文のある画面の入力先を奪わずに、手前に出す
    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            const int topmost = 0x8;
            var parameters = base.CreateParams;
            parameters.ExStyle |= topmost;
            return parameters;
        }
    }
}
