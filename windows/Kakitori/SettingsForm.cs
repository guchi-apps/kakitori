using System.Diagnostics;
using System.Runtime.InteropServices;
using Kakitori.Core;

namespace Kakitori;

/// <summary>ショートカットキー・整形に使う AI（Claude API のキー・ChatGPT のログイン）・自動起動の設定。保存済みの API キーは表示しない</summary>
internal sealed class SettingsForm : Form
{
    private readonly TextBox hotkey = new() { ReadOnly = true, Width = 300 };
    private readonly TextBox editHotkey = new() { ReadOnly = true, Width = 300 };
    private readonly Label hotkeyNote = new() { AutoSize = true, MaximumSize = new Size(420, 0) };
    private readonly TextBox key = new() { UseSystemPasswordChar = true, Width = 420 };
    private readonly Label current = new() { AutoSize = true };
    private readonly Button logIn = new() { AutoSize = true };
    private readonly Button logOut = new() { Text = "ログアウト", AutoSize = true };
    private readonly Label account = new() { AutoSize = true, MaximumSize = new Size(480, 0) };
    /// <summary>ブラウザでの許可を待つ間だけある</summary>
    private CancellationTokenSource? loggingIn;
    private readonly Action suspendHotkey;
    private readonly Action resumeHotkey;
    // 欄で選んだキー。「保存」を押すまでは、使えるようになっているキーと違うことがある
    private HotkeyChoice choice;
    private HotkeyChoice editChoice;

    /// <summary>提供元・キー・ログインのどれかが変わった</summary>
    public event Action? AIChanged;

    /// <param name="suspendHotkey">キーを選ぶ間は、今の組み合わせも押せるように登録を外す</param>
    /// <param name="changeHotkey">保存する。登録できないときは理由を返す</param>
    /// <param name="changeEditHotkey">指示のキーを保存する。登録できないときは理由を返す</param>
    public SettingsForm(HotkeyChoice hotkeyChoice, HotkeyChoice editHotkeyChoice, Action suspendHotkey, Action resumeHotkey,
                        Func<HotkeyChoice, string?> changeHotkey, Func<HotkeyChoice, string?> changeEditHotkey)
    {
        this.suspendHotkey = suspendHotkey;
        this.resumeHotkey = resumeHotkey;
        choice = hotkeyChoice;
        editChoice = editHotkeyChoice;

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

        // 欄を操作する前に読めるように欄の上に置き、結果の表示（hotkeyNote）とは分ける
        var guide = new Label
        {
            Text = "キーを変えるには、欄をクリックして使いたいキーを押し、「保存」を押します。\n"
                   + "使えるのは Ctrl か Alt を含む組み合わせです（Ctrl+A・C・V・X・Z と記号のキーは除く）。\n"
                   + "右側の Alt を押すと「右Alt」として登録し、左の Alt では反応しません。",
            AutoSize = true,
            MaximumSize = new Size(480, 0),
            Margin = new Padding(3, 3, 3, 10),
        };
        var hotkeyLine = HotkeyLine(hotkey, () => choice, changeHotkey);
        var editHotkeyLine = HotkeyLine(editHotkey, () => editChoice, changeEditHotkey);

        var claude = new RadioButton { Text = "Claude API（自分の API キー）", AutoSize = true };
        var chatGPT = new RadioButton { Text = "ChatGPT のプランの枠（Plus・Pro）", AutoSize = true };
        (Settings.Provider == AIProvider.ChatGPT ? chatGPT : claude).Checked = true;
        chatGPT.CheckedChanged += (_, _) =>
        {
            Settings.Provider = chatGPT.Checked ? AIProvider.ChatGPT : AIProvider.Claude;
            AIChanged?.Invoke();
        };

        var save = new Button { Text = "保存", AutoSize = true };
        save.Click += (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(key.Text)) return;
            Settings.ApiKey = key.Text;
            key.Clear();
            ShowApiKey(saved: true);
            AIChanged?.Invoke();
        };
        var delete = new Button { Text = "キーを削除", AutoSize = true };
        delete.Click += (_, _) =>
        {
            Settings.ApiKey = null;
            ShowApiKey(saved: false);
            AIChanged?.Invoke();
        };
        var buttons = new FlowLayoutPanel { AutoSize = true };
        buttons.Controls.AddRange([save, delete]);

        logIn.Click += (_, _) => LogIn();
        logOut.Click += (_, _) => LogOut();
        var usage = new Button { Text = "利用枠を見る", AutoSize = true };
        usage.Click += (_, _) => OpenBrowser(ChatGPTAccount.UsageUrl);
        var accountButtons = new FlowLayoutPanel { AutoSize = true };
        accountButtons.Controls.AddRange([logIn, logOut, usage]);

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
            guide,
            new Label { Text = "ショートカットキー（話す）", AutoSize = true },
            hotkeyLine,
            new Label { Text = "ショートカットキー（選んだ文への声の指示）", AutoSize = true },
            editHotkeyLine,
            hotkeyNote,
            Heading("整形と声の指示に使う AI"),
            claude,
            chatGPT,
            new Label
            {
                Text = "認識した文字・声で指示するときに選んだ文・単語帳の単語を、選んだ提供元（Anthropic か OpenAI）へ\n"
                       + "送ります。音声は送りません。キーやログインが無いときは、認識結果をそのまま入力します。",
                AutoSize = true,
            },
            Heading("Claude API のキー（API の利用料がかかります）"),
            key,
            current,
            buttons,
            Heading("ChatGPT（プランの利用枠を使います）"),
            account,
            accountButtons,
            startup,
        ]);
        Controls.Add(panel);
        ResumeLayout(false);
        PerformLayout();
        AcceptButton = save;
        // 開いただけでキーの登録が外れないように、最初は API キーの欄を選ぶ
        ActiveControl = key;
        ShowApiKey(saved: Settings.ApiKey is not null);
        ShowAccount();
    }

    /// <summary>キーを選ぶ欄と、保存のボタン</summary>
    private FlowLayoutPanel HotkeyLine(TextBox box, Func<HotkeyChoice> selected, Func<HotkeyChoice, string?> change)
    {
        // 保存できているキー。選んだだけのキーや、保存に失敗したキーは入れない
        var saved = selected();
        string BoxText() => selected() == saved ? saved.Title : $"{selected().Title}（未保存）";
        box.Text = BoxText();
        var waiting = "";
        box.Enter += (_, _) =>
        {
            suspendHotkey();
            // キーの入力を待っていることを、欄の中と下の行で示す
            box.Text = "キーを押してください…";
            box.BackColor = SystemColors.Info;
            box.ForeColor = SystemColors.InfoText;
            hotkeyNote.Text = waiting = $"キーの入力を待っています（今の指定は {saved.Title}）";
        };
        box.Leave += (_, _) =>
        {
            if (hotkeyNote.Text == waiting) hotkeyNote.Text = "";
            box.Text = BoxText();
            box.ResetBackColor();
            box.ResetForeColor();
            resumeHotkey();
        };
        var save = new Button { Text = "保存", AutoSize = true };
        save.Click += (_, _) =>
        {
            var error = change(selected());
            if (error is null) saved = selected();
            box.Text = BoxText();
            hotkeyNote.Text = error ?? $"{saved.Title} を使えるようにしました";
        };
        var line = new FlowLayoutPanel { AutoSize = true, WrapContents = false };
        line.Controls.AddRange([box, save]);
        return line;
    }

    private static Label Heading(string text) => new() { Text = text, AutoSize = true, Margin = new Padding(3, 16, 3, 3) };

    public void SelectHotkey() => ActiveControl = hotkey;

    private void ShowApiKey(bool saved) => current.Text = saved ? "保存済みです" : "未設定です";

    /// <param name="message">直前の操作の結果。無ければ今の状態だけを出す</param>
    private void ShowAccount(string? message = null)
    {
        var loggedIn = Settings.ChatGPT.IsLoggedIn;
        account.Text = message ?? (loggedIn ? "ログインしています"
            : Settings.ChatGPT.IsRegistered ? "ログインが切れています。もう一度ログインしてください" : "ログインしていません");
        logIn.Text = loggingIn is not null ? "ログインをやめる" : "ChatGPT にログイン";
        logIn.Enabled = loggingIn is not null || !loggedIn;
        logOut.Enabled = loggingIn is null && Settings.ChatGPT.IsRegistered;
    }

    private async void LogIn()
    {
        if (loggingIn is not null)
        {
            loggingIn.Cancel();
            return;
        }
        using var cancel = loggingIn = new CancellationTokenSource();
        ShowAccount("ブラウザで ChatGPT にログインして、許可してください");
        string? message;
        try
        {
            await new ChatGPTLogin(Settings.ChatGPT, OpenBrowser).RunAsync(cancel.Token);
            message = Settings.Provider == AIProvider.ChatGPT
                ? "ログインしました" : "ログインしました。使うには、上で「ChatGPT のプランの枠」を選んでください";
        }
        catch (OperationCanceledException)
        {
            message = null;
        }
        catch (Exception e)
        {
            // 例外の文には、トークンや戻り先の URL は含まれない
            message = e is ChatGPTLoginException ? e.Message : $"ログインできませんでした: {e.Message}";
        }
        loggingIn = null;
        AIChanged?.Invoke();
        if (!IsDisposed) ShowAccount(message);
    }

    private async void LogOut()
    {
        logIn.Enabled = logOut.Enabled = false;
        string message;
        try
        {
            message = await Settings.ChatGPT.LogOutAsync()
                ? "ログアウトしました"
                : "この PC からは消しましたが、OpenAI 側の取り消しを確かめられませんでした。ChatGPT の設定で kakitori の接続を外してください";
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            message = $"ログイン情報のファイルを消せませんでした: {e.Message}";
        }
        AIChanged?.Invoke();
        if (!IsDisposed) ShowAccount(message);
    }

    private static void OpenBrowser(string url) => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose();

    // ほかの画面へ移る間は、登録を戻す
    protected override void OnDeactivate(EventArgs e)
    {
        base.OnDeactivate(e);
        resumeHotkey();
    }

    protected override void OnActivated(EventArgs e)
    {
        base.OnActivated(e);
        if (ActiveControl == hotkey || ActiveControl == editHotkey) suspendHotkey();
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        resumeHotkey();
        loggingIn?.Cancel();
        base.OnFormClosed(e);
    }

    // Alt を含む組み合わせはメニューの操作に取られるので、ここで受け取る
    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        var box = hotkey.Focused ? hotkey : editHotkey.Focused ? editHotkey : null;
        if (box is null) return base.ProcessCmdKey(ref msg, keyData);
        // 修飾キーだけの間は、続けて押すのを待つ。Tab と Esc は画面の操作に使う
        var code = keyData & Keys.KeyCode;
        if (code is Keys.ControlKey or Keys.ShiftKey or Keys.Menu or Keys.LWin or Keys.RWin
            || ((keyData & (Keys.Control | Keys.Alt)) == 0 && code is Keys.Tab or Keys.Escape))
            return (keyData & (Keys.Control | Keys.Alt)) != 0 || base.ProcessCmdKey(ref msg, keyData);
        var alt = (keyData & Keys.Alt) != 0;
        var pressed = new HotkeyChoice((int)(keyData & Keys.KeyCode),
            (keyData & Keys.Control) != 0, alt, (keyData & Keys.Shift) != 0,
            RightAlt: alt && GetKeyState((int)Keys.RMenu) < 0);
        if (pressed.IsValid)
        {
            if (box == hotkey) choice = pressed;
            else editChoice = pressed;
            box.Text = pressed.Title;
            hotkeyNote.Text = $"{pressed.Title} を選びました。「保存」を押すと使えるようになります";
        }
        else hotkeyNote.Text = pressed.Problem ?? "この組み合わせは使えません";
        // Ctrl も Alt も無いキーは、これまでどおり画面の操作（Enter など）に渡す
        return (keyData & (Keys.Control | Keys.Alt)) != 0 || base.ProcessCmdKey(ref msg, keyData);
    }

    [DllImport("user32.dll")] private static extern short GetKeyState(int key);
}
