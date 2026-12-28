using System.Diagnostics;
using Kakitori.Core;

namespace Kakitori;

/// <summary>
/// タスクトレイに常駐し、ショートカットキーで録音 → 認識 → 整形 → 貼り付けを行う。
/// 認識結果と整形結果は、履歴（オンのとき。暗号化する）のほかには、ファイルにもログにも残さない。
/// </summary>
internal sealed class TrayApp : ApplicationContext
{
    private enum State { Idle, Recording, Working }

    /// <summary>止め忘れたときに録音を終える長さ</summary>
    private static readonly TimeSpan MaximumRecording = TimeSpan.FromMinutes(5);
    private const string AppName = "kakitori";

    private readonly HttpClient apiClient = new();
    // モデルの取得は数百MBあるので、既定の100秒で打ち切らない
    private readonly HttpClient downloadClient = new() { Timeout = Timeout.InfiniteTimeSpan };
    private readonly NotifyIcon tray;
    private readonly Icon idleIcon = Icons.Circle(Color.FromArgb(0xF8, 0xB5, 0x00));
    private readonly Icon recordingIcon = Icons.Circle(Color.FromArgb(0xD9, 0x33, 0x3F));
    private readonly Hotkey hotkey = new();
    private HotkeyChoice choice = Settings.Hotkey;
    /// <summary>設定でキーを選ぶ間は、登録を外している</summary>
    private bool hotkeySuspended;
    private readonly MainForm main;
    private readonly System.Windows.Forms.Timer meter = new() { Interval = 100 };
    private readonly Stopwatch recording = new();
    private readonly StatusWindow status = new();
    private readonly Recorder recorder = new();
    private readonly System.Windows.Forms.Timer limit = new() { Interval = (int)MaximumRecording.TotalMilliseconds };
    private readonly ToolStripMenuItem copyLast;
    private PolishMode mode = Settings.Mode;
    private State state = State.Idle;
    private Task<string>? modelTask;
    private Task<Recognizer>? recognizerTask;
    private readonly ToolStripMenuItem speed = new("認識モデルを読み込んでいません") { Enabled = false };
    private readonly ToolStripMenuItem compare = new("次の録音で GPU と CPU の時間を比べる") { CheckOnClick = true, Enabled = false };
    /// <summary>直前に入力した文。貼り付けられなかったときに取り出す。メモリにだけ持つ</summary>
    private string? lastText;
    private SettingsForm? settings;
    /// <summary>録音中の途中の文字起こし。本番の認識と同時に動かさないよう、終わるのを待ってから使う</summary>
    private CancellationTokenSource? previewing;
    private Task preview = Task.CompletedTask;
    private HistoryForm? history;
    private DictionaryForm? dictionary;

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
                main!.ShowMode(mode.Title());
                foreach (var other in modes) other.Checked = other == item;
            };
            menu.Items.Add(item);
        }
        menu.Items.Insert(0, new ToolStripMenuItem("kakitori を開く", null, (_, _) => ShowMain()));
        menu.Items.Insert(1, new ToolStripSeparator());
        menu.Items.Add(new ToolStripSeparator());
        copyLast = new ToolStripMenuItem("直前の文をコピー", null, (_, _) => Paster.Copy(lastText!)) { Enabled = false };
        menu.Items.Add(copyLast);
        menu.Items.Add("履歴…", null, (_, _) => Open(ref history));
        menu.Items.Add("単語帳…", null, (_, _) => Open(ref dictionary));
        menu.Items.Add(new ToolStripSeparator());
        var live = new ToolStripMenuItem("話しながら文字を表示する") { CheckOnClick = true, Checked = Settings.LivePreview };
        live.CheckedChanged += (_, _) => Settings.LivePreview = live.Checked;
        menu.Items.Add(live);
        menu.Items.Add(speed);
        menu.Items.Add(compare);
        var crashed = Settings.Gpu.DisableAfterCrash();
        var useGpu = new ToolStripMenuItem("GPU で文字起こしする") { CheckOnClick = true, Checked = Settings.Gpu.Enabled };
        useGpu.CheckedChanged += (_, _) =>
        {
            Settings.Gpu.Enabled = useGpu.Checked;
            Notify($"次に起動したときから、{(useGpu.Checked ? "GPU" : "CPU")} で文字起こしします");
        };
        menu.Items.Add(useGpu);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("設定…", null, (_, _) => ShowSettings());
        menu.Items.Add("終了", null, (_, _) => ExitThread());

        main = new MainForm(idleIcon);
        main.RecordClicked += Toggle;
        main.CopyClicked += () => Paster.Copy(lastText!);
        main.ModelRetryClicked += () => _ = RetryModelAsync();
        main.HotkeyRetryClicked += RegisterHotkey;
        main.HotkeyChangeClicked += () => ShowSettings(selectHotkey: true);
        main.ApiKeyClicked += () => ShowSettings();
        // ほかのアプリがキーを放していれば、ウィンドウを選んだときに登録できる
        main.Activated += (_, _) =>
        {
            if (!hotkey.IsRegistered && !hotkeySuspended) RegisterHotkey();
        };
        main.ShowMode(mode.Title());
        main.ShowModel(Light.Wait, "準備しています");
        ShowApiKeyState();

        tray = new NotifyIcon { Icon = idleIcon, ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => ShowMain();
        hotkey.Pressed += Toggle;
        limit.Tick += (_, _) => Toggle();
        meter.Tick += (_, _) => ShowRecording();
        RegisterHotkey();
        ShowMain();
        if (!hotkey.IsRegistered) Notify($"{choice.Title} を登録できません。ほかのアプリが使っています");
        else if (crashed) Notify("前回 GPU を使っている途中で終了したため、CPU で文字起こしします。トレイのメニューで GPU に戻せます");
        _ = PrepareModelAsync();
    }

    /// <summary>ウィンドウを前に出す。2つ目の起動からも呼ぶ</summary>
    public void ShowMain()
    {
        main.Show();
        if (main.WindowState == FormWindowState.Minimized) main.WindowState = FormWindowState.Normal;
        main.Activate();
    }

    private void RegisterHotkey()
    {
        hotkey.Register(choice);
        ShowHotkeyState();
    }

    private void SuspendHotkey()
    {
        hotkeySuspended = true;
        hotkey.Unregister();
    }

    private void ResumeHotkey()
    {
        if (!hotkeySuspended) return;
        hotkeySuspended = false;
        RegisterHotkey();
    }

    /// <summary>登録できたときだけ保存する。できないときは前のキーに戻して、理由を返す</summary>
    private string? ChangeHotkey(HotkeyChoice next)
    {
        hotkeySuspended = false;
        if (!hotkey.Register(next))
        {
            RegisterHotkey();
            return $"{next.Title} はほかのアプリが使っているため、登録できません";
        }
        choice = next;
        Settings.Hotkey = next;
        ShowHotkeyState();
        return null;
    }

    private void ShowHotkeyState()
    {
        if (hotkey.IsRegistered) main.ShowHotkey(Light.Ok, choice.Title, canRetry: false);
        else main.ShowHotkey(Light.Bad, $"{choice.Title} はほかのアプリが使っています", canRetry: true);
        tray.Text = TrayText;
        main.ShowUsage(hotkey.IsRegistered
            ? $"使い方: 文字を入れたい場所にカーソルを置き、{choice.Title} を押して話し、もう一度押すと文が入ります。閉じてもタスクトレイに残ります。"
            : "使い方: ショートカットキーが使えないあいだは、上のボタンで録音して「コピー」で貼り付けてください。閉じてもタスクトレイに残ります。");
    }

    private string TrayText => hotkey.IsRegistered ? $"{AppName}（{choice.Title} で話す）" : AppName;

    private void ShowApiKeyState()
    {
        if (Settings.ApiKey is null) main.ShowApiKey(Light.Wait, "未設定（そのまま入力）");
        else main.ShowApiKey(Light.Ok, "保存済み（整えて入力）");
    }

    private async void Toggle()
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

    private void ShowRecording()
    {
        var elapsed = $"{(int)recording.Elapsed.TotalMinutes}:{recording.Elapsed.Seconds:00}";
        main.ShowRecordButton($"■ 停止（{elapsed}）", recording: true, enabled: true);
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
        main.ShowMessage(null);
        recording.Restart();
        var showText = Settings.LivePreview;
        status.ShowRecording($"{choice.Title} で終了", () => recorder.Level, showText);
        ShowRecording();
        meter.Start();
        limit.Start();
        if (!showText) return;
        previewing = new CancellationTokenSource();
        preview = PreviewAsync(previewing.Token);
    }

    private async Task PreviewAsync(CancellationToken token)
    {
        try
        {
            // 読み込みの失敗は PreloadAsync と FinishAsync が知らせる
            var recognizer = await LoadRecognizerAsync().WaitAsync(token);
            var live = new LivePreview((samples, cancel) => Task.Run(() => recognizer.RecognizeAsync(samples, cancel)));
            while (true)
            {
                await Task.Delay(700, token);
                var text = await live.UpdateAsync(recorder.Read(live.Position), token);
                token.ThrowIfCancellationRequested();
                status.ShowTranscript(text);
            }
        }
        catch (Exception)
        {
            // 打ち切りか失敗。途中の表示が出せなくても、録音と最後の文字起こしは続ける
        }
    }

    private async Task FinishAsync()
    {
        limit.Stop();
        meter.Stop();
        state = State.Working;
        tray.Icon = idleIcon;
        main.ShowRecordButton("処理中…", recording: false, enabled: false);
        // 止めた時点で使っていた画面を、貼り付け先にする。kakitori の画面なら貼らず、ウィンドウに出すだけ
        var target = Paster.ForegroundWindow;
        var own = Paster.IsOwnWindow(target);
        previewing?.Cancel();
        status.ShowWorking("文字起こし中");
        var samples = await recorder.StopAsync();
        await preview;
        if (!Audio.HasSpeech(samples))
        {
            Notify("声が入っていません。マイクの設定を確かめてください");
            Reset();
            return;
        }

        if (LoadRecognizerAsync() is { IsCompleted: false }) status.ShowWorking("認識モデルを読み込み中");
        var recognizer = await LoadRecognizerAsync();
        status.ShowWorking("文字起こし中", recognizer.Device);
        var audio = TimeSpan.FromSeconds((double)samples.Length / Audio.SampleRate);
        var wasGpu = recognizer.UsesGpu;
        var watch = Stopwatch.StartNew();
        var transcript = await Task.Run(() => recognizer.RecognizeAsync(samples));
        var recognition = watch.Elapsed;
        var device = wasGpu && !recognizer.UsesGpu ? "GPU で失敗し CPU" : recognizer.Device;
        Settings.Timings.Add("文字起こし", device, recognition, audio);
        speed.Text = $"{device}: 文字起こし {TimingLog.Seconds(recognition)}";
        ShowModelReady(recognizer);
        compare.Enabled = recognizer.UsesGpu;
        if (transcript.Length == 0)
        {
            Notify("聞き取れませんでした");
            Reset();
            return;
        }

        status.ShowTranscript(transcript);
        var words = LoadWords();
        var text = WordDictionary.Apply(transcript, words);
        status.ShowWorking("整えています");
        var apiKey = Settings.ApiKey;
        watch.Restart();
        var result = await new ClaudePolisher(apiClient).PolishAsync(text, mode, words, apiKey);
        if (apiKey is not null)
        {
            Settings.Timings.Add("整形", "API", watch.Elapsed);
            speed.Text += $"・整形 {TimingLog.Seconds(watch.Elapsed)}";
        }
        var pasted = true;
        var recorded = true;
        if (result.Text.Length > 0)
        {
            lastText = result.Text;
            copyLast.Enabled = true;
            main.ShowResult(result.Text);
            // 貼り付けに失敗しても取り出せるように、先に残す
            recorded = Settings.History.Add(result.Text, transcript, DateTimeOffset.Now);
            if (!own) pasted = await Paster.PasteAsync(result.Text, target);
            // 読めないと確認の画面が出るので、貼り付けた後にする
            if (history is { IsDisposed: false }) history.Reload();
        }
        // 通知は後のもので上書きされるので、1つにまとめる
        var unpolished = result.Notice is null ? "" : $"{result.Notice}整えていません。";
        if (!pasted) Notify($"{unpolished}貼り付け先が変わったため、クリップボードに入れました");
        else if (result.Notice is not null) Notify($"{result.Notice}、認識結果をそのまま{(own ? "表示し" : "入力し")}ました");
        else if (!recorded) Notify("入力した文を履歴に保存できませんでした");

        if (compare.Checked && recognizer.UsesGpu)
        {
            compare.Checked = false;
            status.ShowWorking("CPU の時間を測っています");
            var cpu = await Task.Run(() => recognizer.MeasureCpuAsync(samples));
            Settings.Timings.Add("文字起こし（比較）", "CPU", cpu, audio);
            Notify($"録音 {TimingLog.Seconds(audio)}の文字起こし: GPU {TimingLog.Seconds(recognition)}・CPU {TimingLog.Seconds(cpu)}");
        }
        Reset();
    }

    private void Reset()
    {
        limit.Stop();
        meter.Stop();
        previewing?.Cancel();
        recorder.Cancel();
        state = State.Idle;
        tray.Icon = idleIcon;
        status.Dismiss();
        main.ShowRecordButton("🎙 録音を始める", recording: false, enabled: true);
    }

    /// <summary>モデルを取得した後に、読み込みまで済ませる。失敗していたらやり直す</summary>
    private Task<Recognizer> LoadRecognizerAsync()
    {
        if (recognizerTask is { IsFaulted: false, IsCanceled: false }) return recognizerTask;
        return recognizerTask = LoadAsync();

        async Task<Recognizer> LoadAsync()
        {
            var recognizer = new Recognizer(await modelTask!, Settings.Gpu);
            speed.Text = "認識モデルを読み込み中…";
            main.ShowModel(Light.Wait, "読み込み中");
            try
            {
                var watch = Stopwatch.StartNew();
                await Task.Run(recognizer.LoadAsync);
                Settings.Timings.Add("読み込み", recognizer.Device, watch.Elapsed);
                speed.Text = $"{recognizer.Device}: 読み込み {TimingLog.Seconds(watch.Elapsed)}";
                compare.Enabled = recognizer.UsesGpu;
                ShowModelReady(recognizer);
                return recognizer;
            }
            catch
            {
                speed.Text = "認識モデルを読み込めませんでした";
                main.ShowModel(Light.Bad, "読み込めませんでした", canRetry: true);
                throw;
            }
        }
    }

    private void ShowModelReady(Recognizer recognizer) =>
        main.ShowModel(Light.Ok, $"準備できました（{recognizer.Device}）");

    private Task RetryModelAsync() =>
        modelTask is { IsCompletedSuccessfully: true } ? PreloadAsync() : PrepareModelAsync();

    private async Task PreloadAsync()
    {
        try
        {
            await LoadRecognizerAsync();
        }
        catch (Exception e)
        {
            Notify($"認識モデルを読み込めませんでした。次に話したときに再試行します（{e.Message}）");
        }
    }

    private Task PrepareModelAsync()
    {
        if (modelTask is { IsFaulted: false, IsCanceled: false }) return modelTask;
        modelTask = DownloadAsync();
        _ = PreloadAfterDownloadAsync(modelTask);
        return modelTask;

        async Task PreloadAfterDownloadAsync(Task download)
        {
            // 取得の失敗は DownloadAsync が知らせる
            await download.ContinueWith(_ => { }, TaskScheduler.Default);
            if (download.IsCompletedSuccessfully) await PreloadAsync();
        }

        async Task<string> DownloadAsync()
        {
            var model = SpeechModel.Default;
            var downloading = !File.Exists(Path.Combine(Settings.ModelDirectory, model.FileName));
            if (downloading) Notify($"認識モデル（約{model.Size / 1_000_000}MB）をダウンロードします");
            var progress = new Progress<int>(percent =>
            {
                if (!downloading) return;
                tray.Text = $"{AppName}（モデルを取得中 {percent}%）";
                main.ShowModel(Light.Wait, $"ダウンロード中 {percent}%");
            });
            main.ShowModel(Light.Wait, downloading ? "ダウンロードしています" : "確かめています");
            try
            {
                var path = await Task.Run(() => model.EnsureAsync(downloadClient, Settings.ModelDirectory, progress));
                if (downloading) Notify($"準備ができました。{choice.Title} で話せます");
                return path;
            }
            catch (Exception e)
            {
                main.ShowModel(Light.Bad, "取得できませんでした", canRetry: true);
                Notify($"認識モデルを取得できませんでした。「再試行」か次の録音でやり直します（{e.Message}）");
                throw;
            }
            finally
            {
                downloading = false;
                tray.Text = TrayText;
            }
        }
    }

    private void Notify(string message)
    {
        main.ShowMessage(message);
        tray.ShowBalloonTip(5000, AppName, message, ToolTipIcon.Info);
    }

    private void ShowSettings(bool selectHotkey = false)
    {
        if (settings is null or { IsDisposed: true })
        {
            settings = new SettingsForm(choice, SuspendHotkey, ResumeHotkey, ChangeHotkey);
            settings.ApiKeyChanged += ShowApiKeyState;
        }
        settings.Show();
        settings.Activate();
        if (selectHotkey) settings.SelectHotkey();
    }

    /// <summary>単語帳を読めなくても、文の入力は続ける</summary>
    private static List<DictionaryWord> LoadWords()
    {
        try
        {
            return Settings.Words.Load();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return [];
        }
    }

    private static void Open<T>(ref T? form) where T : Form, new()
    {
        if (form is null or { IsDisposed: true }) form = new T();
        form.Show();
        form.Activate();
    }

    protected override void ExitThreadCore()
    {
        meter.Stop();
        tray.Visible = false;
        tray.Dispose();
        hotkey.Dispose();
        previewing?.Cancel();
        recorder.Cancel();
        // 認識の途中で解放すると落ちるので、そのときはプロセスの終了に任せる
        if (state != State.Working && preview.IsCompleted && recognizerTask is { IsCompletedSuccessfully: true }) recognizerTask.Result.Dispose();
        // 使っている途中でも、自分で終了したときは落ちた扱いにしない
        Settings.Gpu.End();
        base.ExitThreadCore();
    }
}
