using Kakitori.Core;

namespace Kakitori;

/// <summary>
/// タスクトレイに常駐し、ショートカットキーで録音 → 認識 → 整形 → 貼り付けを行う。
/// 認識結果と整形結果は、ファイルにもログにも残さない。
/// </summary>
internal sealed class TrayApp : ApplicationContext
{
    private enum State { Idle, Recording, Working }

    /// <summary>止め忘れたときに録音を終える長さ</summary>
    private static readonly TimeSpan MaximumRecording = TimeSpan.FromMinutes(5);
    private const string AppName = "kakitori";
    private const string HotkeyName = "Ctrl+Alt+Space";

    private readonly HttpClient apiClient = new();
    // モデルの取得は数百MBあるので、既定の100秒で打ち切らない
    private readonly HttpClient downloadClient = new() { Timeout = Timeout.InfiniteTimeSpan };
    private readonly NotifyIcon tray;
    private readonly Icon idleIcon = Icons.Circle(Color.FromArgb(0xF8, 0xB5, 0x00));
    private readonly Icon recordingIcon = Icons.Circle(Color.FromArgb(0xD9, 0x33, 0x3F));
    private readonly Hotkey hotkey;
    private readonly StatusWindow status = new();
    private readonly Recorder recorder = new();
    private readonly Recognizer recognizer = new();
    private readonly System.Windows.Forms.Timer limit = new() { Interval = (int)MaximumRecording.TotalMilliseconds };
    private readonly ToolStripMenuItem copyLast;
    private PolishMode mode = Settings.Mode;
    private State state = State.Idle;
    private Task<string>? modelTask;
    /// <summary>直前に入力した文。貼り付けられなかったときに取り出す。メモリにだけ持つ</summary>
    private string? lastText;
    private SettingsForm? settings;

    public TrayApp()
    {
        var menu = new ContextMenuStrip();
        var modes = Enum.GetValues<PolishMode>()
            .Select(value => new ToolStripMenuItem(value.Title()) { Tag = value, Checked = value == mode })
            .ToArray();
        foreach (var item in modes)
        {
            item.Click += (_, _) =>
            {
                mode = (PolishMode)item.Tag!;
                Settings.Mode = mode;
                foreach (var other in modes) other.Checked = other == item;
            };
            menu.Items.Add(item);
        }
        menu.Items.Add(new ToolStripSeparator());
        copyLast = new ToolStripMenuItem("直前の文をコピー", null, (_, _) => Paster.Copy(lastText!)) { Enabled = false };
        menu.Items.Add(copyLast);
        menu.Items.Add("設定…", null, (_, _) => ShowSettings());
        menu.Items.Add("終了", null, (_, _) => ExitThread());

        tray = new NotifyIcon { Icon = idleIcon, Text = $"{AppName}（{HotkeyName} で話す）", ContextMenuStrip = menu, Visible = true };
        hotkey = new Hotkey(Keys.Space, control: true, alt: true);
        hotkey.Pressed += OnHotkey;
        limit.Tick += (_, _) => OnHotkey();
        if (!hotkey.IsRegistered) Notify($"{HotkeyName} を登録できません。ほかのアプリが使っています");
        _ = PrepareModelAsync();
    }

    private async void OnHotkey()
    {
        try
        {
            switch (state)
            {
                case State.Idle: StartRecording(); break;
                case State.Recording: await FinishAsync(); break;
            }
        }
        catch (Exception e)
        {
            // 例外の文には、認識結果や API キーは含まれない
            Notify($"失敗しました: {e.Message}");
            Reset();
        }
    }

    private void StartRecording()
    {
        if (modelTask is not { IsCompletedSuccessfully: true })
        {
            _ = PrepareModelAsync();
            Notify("認識モデルを準備しています。終わったらもう一度押してください");
            return;
        }
        recorder.Start();
        state = State.Recording;
        tray.Icon = recordingIcon;
        status.Display($"録音中（{HotkeyName} で終了）");
        limit.Start();
    }

    private async Task FinishAsync()
    {
        limit.Stop();
        state = State.Working;
        tray.Icon = idleIcon;
        // 止めた時点で使っていた画面を、貼り付け先にする
        var target = Paster.ForegroundWindow;
        var samples = await recorder.StopAsync();
        if (!Audio.HasSpeech(samples))
        {
            Notify("声が入っていません。マイクの設定を確かめてください");
            Reset();
            return;
        }

        status.Display("文字起こし中…");
        var model = await modelTask!;
        var transcript = await Task.Run(() => recognizer.RecognizeAsync(model, samples));
        if (transcript.Length == 0)
        {
            Notify("聞き取れませんでした");
            Reset();
            return;
        }

        status.Display("整えています…");
        var result = await new ClaudePolisher(apiClient).PolishAsync(transcript, mode, Settings.ApiKey);
        var pasted = true;
        if (result.Text.Length > 0)
        {
            lastText = result.Text;
            copyLast.Enabled = true;
            pasted = await Paster.PasteAsync(result.Text, target);
        }
        // 通知は後のもので上書きされるので、1つにまとめる
        var unpolished = result.Notice is null ? "" : $"{result.Notice}整えていません。";
        if (!pasted) Notify($"{unpolished}貼り付け先が変わったため、クリップボードに入れました");
        else if (result.Notice is not null) Notify($"{result.Notice}、認識結果をそのまま入力しました");
        Reset();
    }

    private void Reset()
    {
        limit.Stop();
        recorder.Cancel();
        state = State.Idle;
        tray.Icon = idleIcon;
        status.Hide();
    }

    private Task PrepareModelAsync()
    {
        if (modelTask is { IsFaulted: false, IsCanceled: false }) return modelTask;
        return modelTask = DownloadAsync();

        async Task<string> DownloadAsync()
        {
            var model = SpeechModel.Default;
            var downloading = !File.Exists(Path.Combine(Settings.ModelDirectory, model.FileName));
            if (downloading) Notify($"認識モデル（約{model.Size / 1_000_000}MB）をダウンロードします");
            var progress = new Progress<int>(percent =>
            {
                if (downloading) tray.Text = $"{AppName}（モデルを取得中 {percent}%）";
            });
            try
            {
                var path = await Task.Run(() => model.EnsureAsync(downloadClient, Settings.ModelDirectory, progress));
                if (downloading) Notify($"準備ができました。{HotkeyName} で話せます");
                return path;
            }
            catch (Exception e)
            {
                Notify($"認識モデルを取得できませんでした。{HotkeyName} で再試行します（{e.Message}）");
                throw;
            }
            finally
            {
                downloading = false;
                tray.Text = $"{AppName}（{HotkeyName} で話す）";
            }
        }
    }

    private void Notify(string message) => tray.ShowBalloonTip(5000, AppName, message, ToolTipIcon.Info);

    private void ShowSettings()
    {
        if (settings is null or { IsDisposed: true }) settings = new SettingsForm();
        settings.Show();
        settings.Activate();
    }

    protected override void ExitThreadCore()
    {
        tray.Visible = false;
        tray.Dispose();
        hotkey.Dispose();
        recorder.Cancel();
        // 認識の途中で解放すると落ちるので、そのときはプロセスの終了に任せる
        if (state != State.Working) recognizer.Dispose();
        base.ExitThreadCore();
    }
}
