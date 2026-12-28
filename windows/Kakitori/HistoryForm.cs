using Kakitori.Core;

namespace Kakitori;

/// <summary>入力した文の履歴。探す・コピーする・消す</summary>
internal sealed class HistoryForm : Form
{
    private readonly TextBox query = new() { PlaceholderText = "文を探す", Dock = DockStyle.Fill };
    private readonly ListView list = new()
    {
        View = View.Details,
        FullRowSelect = true,
        MultiSelect = false,
        HideSelection = false,
        HeaderStyle = ColumnHeaderStyle.Nonclickable,
        Dock = DockStyle.Fill,
    };
    private readonly TextBox detail = new()
    {
        Multiline = true,
        ReadOnly = true,
        ScrollBars = ScrollBars.Vertical,
        Dock = DockStyle.Fill,
    };
    private readonly Button copy = new() { Text = "コピー", AutoSize = true };
    private readonly Button copyRaw = new() { Text = "認識結果をコピー", AutoSize = true };
    private readonly Button delete = new() { Text = "削除", AutoSize = true };
    private readonly Button deleteAll = new() { Text = "すべて削除…", AutoSize = true };
    private List<HistoryEntry> entries = [];

    private HistoryEntry? Selected => list.SelectedItems.Count == 0 ? null : (HistoryEntry)list.SelectedItems[0].Tag!;

    public HistoryForm()
    {
        Text = "kakitori の履歴";
        Font = new Font("Yu Gothic UI", 10);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(720, 560);
        MinimumSize = new Size(520, 400);
        StartPosition = FormStartPosition.CenterScreen;

        list.Columns.Add("日時", 130);
        list.Columns.Add("文", 540);
        list.SelectedIndexChanged += (_, _) => ShowDetail();
        list.DoubleClick += (_, _) => copy.PerformClick();
        query.TextChanged += (_, _) => ShowList();
        copy.Click += (_, _) => Paster.Copy(Selected!.Text);
        copyRaw.Click += (_, _) => Paster.Copy(Selected!.Raw!);
        delete.Click += (_, _) => Change(() => Settings.History.Delete(Selected!.Id));
        deleteAll.Click += (_, _) =>
        {
            var answer = MessageBox.Show(this, "履歴をすべて削除しますか？元に戻せません。", Text,
                                         MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (answer == DialogResult.Yes) Change(Settings.History.DeleteAll);
        };

        var enabled = new CheckBox
        {
            Text = $"入力した文を残す（新しい{History.Limit}件まで。この PC の中だけに保存します）",
            AutoSize = true,
            Checked = Settings.History.Enabled,
        };
        enabled.CheckedChanged += (_, _) => Change(() => Settings.History.Enabled = enabled.Checked);

        var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill };
        buttons.Controls.AddRange([copy, copyRaw, delete, deleteAll]);
        var panel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(12) };
        panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        panel.RowStyles.Add(new RowStyle(SizeType.Percent, 65));
        panel.RowStyles.Add(new RowStyle(SizeType.Percent, 35));
        panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        panel.Controls.AddRange([enabled, query, list, detail, buttons]);
        Controls.Add(panel);
        Reload();
    }

    /// <summary>保存されている履歴を読み直す。選んでいる文と検索はそのまま残す</summary>
    public void Reload()
    {
        try
        {
            entries = Settings.History.Load();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            ShowError(e);
        }
        ShowList();
    }

    private void ShowList()
    {
        var selected = Selected?.Id;
        var word = query.Text.Trim();
        list.BeginUpdate();
        list.Items.Clear();
        foreach (var entry in entries.Where(entry => Contains(entry.Text) || Contains(entry.Raw)))
        {
            var line = entry.Text.ReplaceLineEndings(" ");
            // 長い文は一覧に出しきれないので、下の欄で全文を見せる
            var item = new ListViewItem([entry.Date.LocalDateTime.ToString("yyyy/MM/dd HH:mm"), line[..Math.Min(line.Length, 200)]])
            {
                Tag = entry,
            };
            list.Items.Add(item);
            if (entry.Id == selected) item.Selected = true;
        }
        list.EndUpdate();
        ShowDetail();

        bool Contains(string? text) => text?.Contains(word, StringComparison.OrdinalIgnoreCase) == true;
    }

    private void ShowDetail()
    {
        var entry = Selected;
        var text = entry is null ? "" : entry.Raw is null ? entry.Text : $"{entry.Text}\n\n認識結果:\n{entry.Raw}";
        detail.Text = text.ReplaceLineEndings();
        copy.Enabled = delete.Enabled = entry is not null;
        copyRaw.Enabled = entry?.Raw is not null;
        deleteAll.Enabled = entries.Count > 0;
    }

    private void Change(Action action)
    {
        try
        {
            action();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            ShowError(e);
        }
        Reload();
    }

    private void ShowError(Exception e) =>
        MessageBox.Show(this, $"履歴のファイルを扱えませんでした: {e.Message}", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
}
