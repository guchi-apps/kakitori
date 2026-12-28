using Kakitori.Core;

namespace Kakitori;

/// <summary>単語帳。単語と、その聞き取られ方を登録する</summary>
internal sealed class DictionaryForm : Form
{
    private readonly ListView list = new()
    {
        View = View.Details,
        FullRowSelect = true,
        MultiSelect = false,
        HideSelection = false,
        HeaderStyle = ColumnHeaderStyle.Nonclickable,
        Dock = DockStyle.Fill,
    };
    private readonly TextBox word = new() { Dock = DockStyle.Fill };
    private readonly TextBox aliases = new() { Dock = DockStyle.Fill };
    private readonly Button save = new() { AutoSize = true };
    private readonly Button clear = new() { Text = "選択をやめる", AutoSize = true };
    private readonly Button delete = new() { Text = "削除", AutoSize = true };
    private List<DictionaryWord> words = [];

    /// <summary>選んでいる単語の位置。選んでいなければ -1</summary>
    private int Selected => list.SelectedIndices.Count == 0 ? -1 : list.SelectedIndices[0];

    public DictionaryForm()
    {
        Text = "kakitori の単語帳";
        Font = new Font("Yu Gothic UI", 10);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(600, 520);
        MinimumSize = new Size(480, 420);
        StartPosition = FormStartPosition.CenterScreen;

        list.Columns.Add("単語", 200);
        list.Columns.Add("聞き取られ方", 350);
        list.SelectedIndexChanged += (_, _) => ShowSelected();
        save.Click += (_, _) => SaveWord();
        clear.Click += (_, _) => list.SelectedItems.Clear();
        delete.Click += (_, _) => Store(words.Where((_, index) => index != Selected).ToList());

        var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill };
        buttons.Controls.AddRange([save, clear, delete]);
        var panel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(12) };
        panel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        for (var i = 0; i < 6; i++) panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        panel.Controls.AddRange([
            list,
            new Label { Text = "単語", AutoSize = true, Margin = new Padding(3, 8, 3, 0) },
            word,
            new Label { Text = "聞き取られ方（任意）", AutoSize = true, Margin = new Padding(3, 8, 3, 0) },
            aliases,
            buttons,
            new Label
            {
                Text = "いつも違う表記で入るときに、その表記を「聞き取られ方」に書くと、単語に置き換えます。\n"
                       + $"{WordDictionary.MinimumAliasLength}文字以上で、複数は「、」で区切ります。\n"
                       + "AI で整えるときと声で指示するときは、登録した単語も、設定で選んだ提供元（Anthropic か OpenAI）へ送ります。",
                AutoSize = true,
            },
        ]);
        Controls.Add(panel);
        AcceptButton = save;
        Reload();
    }

    private void SaveWord()
    {
        var text = word.Text.Trim();
        if (text.Length == 0) return;
        var selected = Selected;
        if (words.Where((entry, index) => index != selected && entry.Word == text).Any())
        {
            Warn("この単語は登録済みです。一覧で選ぶと直せます");
            return;
        }
        if (selected < 0 && words.Count >= WordDictionary.Limit)
        {
            Warn($"登録できるのは{WordDictionary.Limit}語までです");
            return;
        }
        var parsed = WordDictionary.ParseAliases(aliases.Text, text);
        var entry = new DictionaryWord(text, parsed);
        var changed = words.ToList();
        if (selected < 0) changed.Add(entry);
        else changed[selected] = entry;
        Store(changed);
    }

    /// <summary>保存できなかったときは、一覧も入力欄も変えない</summary>
    private void Store(List<DictionaryWord> changed)
    {
        try
        {
            Settings.Words.Save(changed);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Warn($"単語帳を保存できませんでした: {e.Message}");
            return;
        }
        ShowList(changed);
    }

    private void Reload()
    {
        try
        {
            ShowList(Settings.Words.Load());
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // 空の一覧で上書きして、登録済みの単語を消さないようにする。削除のボタンも止める
            ShowList([]);
            save.Enabled = false;
            Warn($"単語帳を読めないので、登録を消さないように保存を止めています。画面を開き直してください: {e.Message}");
        }
    }

    private void ShowList(List<DictionaryWord> loaded)
    {
        list.BeginUpdate();
        // 消している間も選択の変化が届くので、位置がずれないように一覧を先に空にする
        list.Items.Clear();
        words = loaded;
        foreach (var entry in words) list.Items.Add(new ListViewItem([entry.Word, string.Join("、", entry.Aliases)]));
        list.EndUpdate();
        ShowSelected();
    }

    private void ShowSelected()
    {
        var entry = Selected < 0 ? null : words[Selected];
        word.Text = entry?.Word ?? "";
        aliases.Text = entry is null ? "" : string.Join("、", entry.Aliases);
        save.Text = entry is null ? "追加" : "変更を保存";
        clear.Enabled = delete.Enabled = entry is not null;
    }

    private void Warn(string message) => MessageBox.Show(this, message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
}
