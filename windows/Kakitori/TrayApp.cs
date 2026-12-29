using System.Diagnostics;
using Kakitori.Core;

namespace Kakitori;

/// <summary>
/// タスクトレイに常駐し、ショートカットキーで録音 → 認識 → 整形 → 貼り付けを行う。
/// 認識結果と整形結果は、履歴（オンのとき。暗号化する）のほかには、ファイルにもログにも残さない。
/// ほかのアプリで選んだ文は、指示のキーで録音し、声で直す・質問する。選んだ文・指示・答えは、履歴にも残さない。
/// </summary>
internal sealed class TrayApp : ApplicationContext
{
    private enum State { Idle, Recording, Working }

    /// <summary>止め忘れたときに録音を終える長さ</summary>
    private static readonly TimeSpan MaximumRecording = TimeSpan.FromMinutes(5);
    private const string AppName = "kakitori";
    private static readonly TimeSpan UpdateInterval = TimeSpan.FromHours(6);
    /// <summary>自動で更新するまでに、PC に触っていない長さ。起動し直すと「直前の文をコピー」の文も消える</summary>
    private static readonly TimeSpan UpdateIdle = TimeSpan.FromMinutes(10);

    /// <summary>声で指示する文と、それを選んでいた画面</summary>
    private sealed record Selection(string Text, IntPtr Window);

    // 打ち切りは TextPolisher が文の長さに応じて行う
    private readonly HttpClient apiClient = new() { Timeout = Timeout.InfiniteTimeSpan };
    // モデルの取得は数百MBあるので、既定の100秒で打ち切らない
    private readonly HttpClient downloadClient = new() { Timeout = Timeout.InfiniteTimeSpan };
    private readonly NotifyIcon tray;
    private readonly Icon idleIcon = Icons.Circle(Color.FromArgb(0xF8, 0xB5, 0x00));
    private readonly Icon recordingIcon = Icons.Circle(Color.FromArgb(0xD9, 0x33, 0x3F));
    private readonly Hotkey hotkey = new();
    private readonly Hotkey editHotkey = new();
    private HotkeyChoice choice = Settings.Hotkey;
    private HotkeyChoice editChoice = Settings.EditHotkey;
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
    /// <summary>今の録音が指示のときの、選んだ文。ふつうの録音では null</summary>
    private Selection? selection;
    /// <summary>指示の応答を待つ間だけある。もう一度キーを押すとやめる</summary>
    private CancellationTokenSource? editing;
    private EditForm? editForm;
    /// <summary>録音中の途中の文字起こし。本番の認識と同時に動かさないよう、終わるのを待ってから使う</summary>
    private CancellationTokenSource? previewing;
    private Task preview = Task.CompletedTask;
    private HistoryForm? history;
    private DictionaryForm? dictionary;
    private readonly System.Windows.Forms.Timer updateTimer = new() { Interval = 60_000 };
    private readonly ToolStripMenuItem updateItem = new();
    /// <summary>新しい版の確認中か入れ替え中。重ねて始めると、ウィンドウの表示が上書きされる</summary>
    private bool updateBusy;
    private DateTimeOffset nextUpdateCheck = DateTimeOffset.MinValue;
    /// <summary>取得も照合も済んだ新しい版</summary>
    private (Version Version, string Setup)? readyUpdate;

    /// <param name="background">更新の後の起動で、ウィンドウを開かない（ウィンドウから更新したときは開く）</param>
    public TrayApp(bool background)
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
        if (Installation.IsInstalled)
        {
            updateItem.Text = $"更新を確認する（今は v{Installation.Version}）";
            updateItem.Click += (_, _) => _ = UpdateNowAsync(fromWindow: false);
            menu.Items.Add(updateItem);
            var auto = new ToolStripMenuItem("自動で更新する") { CheckOnClick = true, Checked = Settings.AutoUpdate };
            auto.CheckedChanged += (_, _) => Settings.AutoUpdate = auto.Checked;
            menu.Items.Add(auto);
            menu.Items.Add(new ToolStripSeparator());
            updateTimer.Tick += (_, _) => _ = AutoUpdateAsync();
            updateTimer.Start();
        }
        menu.Items.Add("設定…", null, (_, _) => ShowSettings());
        menu.Items.Add("終了", null, (_, _) => ExitThread());

        main = new MainForm(idleIcon);
        main.RecordClicked += Toggle;
        main.CopyClicked += () => Paster.Copy(lastText!);
        main.ModelRetryClicked += () => _ = RetryModelAsync();
        main.HotkeyRetryClicked += RegisterHotkey;
        main.HotkeyChangeClicked += () => ShowSettings(selectHotkey: true);
        main.AIClicked += () => ShowSettings();
        // ほかのアプリがキーを放していれば、ウィンドウを選んだときに登録できる
        main.Activated += (_, _) =>
        {
            if (!(hotkey.IsRegistered && editHotkey.IsRegistered) && !hotkeySuspended) RegisterHotkey();
        };
        main.ShowMode(mode.Title());
        main.ShowVersion(Installation.Version);
        if (Installation.IsInstalled)
        {
            main.UpdateClicked += () => _ = UpdateNowAsync(fromWindow: true);
            ShowUpdateState(UpdateNote.None);
        }
        main.ShowModel(Light.Wait, "準備しています");
        ShowAIState();

        tray = new NotifyIcon { Icon = idleIcon, ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => ShowMain();
        hotkey.Pressed += Toggle;
        editHotkey.Pressed += StartInstruction;
        limit.Tick += (_, _) => Toggle();
        meter.Tick += (_, _) => ShowRecording();
        RegisterHotkey();
        if (!background) ShowMain();
        var notice = !hotkey.IsRegistered ? $"{choice.Title} を登録できません。ほかのアプリが使っています"
            : !editHotkey.IsRegistered ? $"{editChoice.Title} を登録できないため、声で指示できません。ほかのアプリが使っています"
            : crashed ? "前回 GPU を使っている途中で終了したため、CPU で文字起こしします。トレイのメニューで GPU に戻せます"
            : null;
        // 1回しか知らせないので、ほかの通知があっても一緒に出す
        var updated = Settings.Updates.Finish(Installation.Version) switch
        {
            UpdateOutcome.Updated => $"v{Installation.Version} に更新しました",
            UpdateOutcome.Failed => "更新できませんでした。トレイのメニューの「更新を確認する」でやり直せます",
            _ => null,
        };
        if (updated is not null) notice = updated + (notice is null ? "" : $"\n{notice}");
        if (notice is not null) Notify(notice);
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
        editHotkey.Register(editChoice);
        ShowHotkeyState();
    }

    private void SuspendHotkey()
    {
        hotkeySuspended = true;
        hotkey.Unregister();
        editHotkey.Unregister();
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
        if (next.Overlaps(editChoice))
            return $"{next.Title} は、選んだ文への声の指示（{editChoice.Title}）と重なるため、登録できません";
        hotkeySuspended = false;
        if (!hotkey.Register(next))
        {
            RegisterHotkey();
            return $"{next.Title} はほかのアプリが使っているため、登録できません";
        }
        editHotkey.Register(editChoice);
        choice = next;
        Settings.Hotkey = next;
        // 録音のキーを変えても、次の起動で指示のキーが変わらないように残す
        Settings.EditHotkey = editChoice;
        ShowHotkeyState();
        return null;
    }

    /// <summary>ChangeHotkey の指示のキー版</summary>
    private string? ChangeEditHotkey(HotkeyChoice next)
    {
        if (next.Overlaps(choice)) return $"{next.Title} は、話すキー（{choice.Title}）と重なるため、登録できません";
        hotkeySuspended = false;
        if (!editHotkey.Register(next))
        {
            RegisterHotkey();
            return $"{next.Title} はほかのアプリが使っているため、登録できません";
        }
        hotkey.Register(choice);
        editChoice = next;
        Settings.EditHotkey = next;
        ShowHotkeyState();
        return null;
    }

    private void ShowHotkeyState()
    {
        if (hotkey.IsRegistered && editHotkey.IsRegistered) main.ShowHotkey(Light.Ok, choice.Title, canRetry: false);
        else if (hotkey.IsRegistered)
            main.ShowHotkey(Light.Wait, $"{choice.Title}（声の指示の {editChoice.Title} は、ほかのアプリが使っています）", canRetry: true);
        else main.ShowHotkey(Light.Bad, $"{choice.Title} はほかのアプリが使っています", canRetry: true);
        tray.Text = TrayText;
        var instruction = editHotkey.IsRegistered
            ? $"文を選んで {editChoice.Title} を押すと、声で直す・質問することができます。" : "";
        main.ShowUsage(hotkey.IsRegistered
            ? $"使い方: 文字を入れたい場所にカーソルを置き、{choice.Title} を押して話し、もう一度押すと文が入ります。{instruction}閉じてもタスクトレイに残ります。"
            : "使い方: ショートカットキーが使えないあいだは、上のボタンで録音して「コピー」で貼り付けてください。閉じてもタスクトレイに残ります。");
    }

    private string TrayText => hotkey.IsRegistered ? $"{AppName}（{choice.Title} で話す）" : AppName;

    private void ShowAIState()
    {
        var access = Settings.Access;
        if (access.MissingNotice is null) main.ShowAI(Light.Ok, $"{access.Name}（整えて入力）");
        else main.ShowAI(Light.Wait, $"{access.Name}: {(access is AIAccess.ChatGPT ? "未ログイン" : "キー未設定")}（そのまま入力）");
    }

    private async void Toggle()
    {
        try
        {
            switch (state)
            {
                case State.Idle: StartRecording(); break;
                case State.Recording: await FinishAsync(); break;
                case State.Working: editing?.Cancel(); break;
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

    private async void StartInstruction()
    {
        // 録音を止める・応答を待つのをやめるのは、どちらのキーでもよい
        if (state != State.Idle)
        {
            Toggle();
            return;
        }
        try
        {
            await StartInstructionAsync();
        }
        catch (Exception e)
        {
            Notify($"失敗しました: {e.Message}");
            Reset();
        }
    }

    private async Task StartInstructionAsync()
    {
        if (Settings.Access.MissingNotice is { } missing)
        {
            Notify($"{missing}、声で指示できません。「設定…」で準備してください");
            return;
        }
        if (Paster.IsOwnWindow(Paster.ForegroundWindow))
        {
            Notify("kakitori の画面の文には使えません。ほかのアプリで文を選んでください");
            return;
        }
        if (modelTask is { IsCompletedSuccessfully: true })
        {
            // 選んだ文を読む間に、別の録音を始めさせない
            state = State.Working;
            var window = Paster.ForegroundWindow;
            var text = await Paster.ReadSelectionAsync(window);
            if (string.IsNullOrWhiteSpace(text) || TextPolisher.CountCharacters(text) > TextPolisher.EditLimit)
            {
                Notify(string.IsNullOrWhiteSpace(text)
                    ? $"文を選んでから {editChoice.Title} を押してください"
                    : $"選んだ文が長すぎます（{TextPolisher.EditLimit:N0}文字まで）");
                Reset();
                return;
            }
            selection = new Selection(text, window);
        }
        StartRecording();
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
        status.ShowRecording(selection is null ? $"{choice.Title} で終了" : $"選んだ文への指示・{choice.Title} で終了", () => recorder.Level, showText);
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
        // 止めた時点で使っていた画面を、貼り付け先にする。kakitori の画面なら貼らず、メインウィンドウに出す
        var target = Paster.ForegroundWindow;
        var own = Paster.IsOwnWindow(target);
        previewing?.Cancel();
        status.ShowWorking("文字起こし中");
        float[] samples;
        try
        {
            samples = await recorder.StopAsync();
        }
        finally
        {
            // 停止に失敗しても、途中の認識が終わるまでは次の録音を始めさせない
            await preview;
        }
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
        if (selection is { } selected)
        {
            await EditAsync(selected, text, words);
            Reset();
            return;
        }
        status.ShowWorking("整えています");
        var access = Settings.Access;
        var ready = access.MissingNotice is null;
        watch.Restart();
        var result = await new TextPolisher(apiClient).PolishAsync(text, mode, words, access);
        // 使っている途中でログインが切れることがある
        ShowAIState();
        if (ready)
        {
            Settings.Timings.Add("整形", access.Name, watch.Elapsed);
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
            // 単語帳や履歴の画面の後ろに隠れていると、文が出たことに気づけない
            else if (target != main.Handle) ShowMain();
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

    /// <summary>指示のとおりに直した文か質問への答えを、ウィンドウに出す。元の文はまだ変えない</summary>
    private async Task EditAsync(Selection selected, string instruction, IReadOnlyList<DictionaryWord> words)
    {
        status.ShowWorking("考えています", $"{choice.Title} でやめる");
        var access = Settings.Access;
        var watch = Stopwatch.StartNew();
        using var cancel = editing = new CancellationTokenSource();
        EditResult result;
        try
        {
            result = await new TextPolisher(apiClient).EditAsync(selected.Text, instruction, words, access, cancel.Token);
        }
        catch (OperationCanceledException)
        {
            Notify("やめました。文は変えていません");
            return;
        }
        finally
        {
            editing = null;
        }
        Settings.Timings.Add("声の指示", access.Name, watch.Elapsed);
        ShowAIState();
        if (result.Kind == EditKind.Failed)
        {
            Notify(result.Text);
            return;
        }
        editForm?.Close();
        editForm = new EditForm(instruction, result);
        editForm.ReplaceClicked += form => ReplaceAsync(form, selected, result.Text);
        editForm.Show();
    }

    private async void ReplaceAsync(EditForm form, Selection selected, string text)
    {
        if (state != State.Idle)
        {
            Notify("録音や処理が終わってから、もう一度押してください");
            return;
        }
        // 置き換える間に、録音を始めさせない
        state = State.Working;
        try
        {
            if (text.Length > 0)
            {
                lastText = text;
                copyLast.Enabled = true;
                main.ShowResult(text);
            }
            if (await Paster.ReplaceSelectionAsync(text, selected.Text, selected.Window)) form.Close();
            else Notify("選んだ文が変わったため、置き換えていません" + (text.Length > 0 ? "。直した文はクリップボードに入れました" : ""));
        }
        catch (Exception e)
        {
            Notify($"置き換えられませんでした: {e.Message}");
        }
        finally
        {
            state = State.Idle;
        }
    }

    private void Reset()
    {
        selection = null;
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

    /// <summary>1分ごとに呼ぶ。新しい版を取得しておき、PC を使っていないときに入れ替える</summary>
    private async Task AutoUpdateAsync()
    {
        if (!Settings.AutoUpdate || updateBusy) return;
        if (DateTimeOffset.Now >= nextUpdateCheck)
        {
            try
            {
                await FindUpdateAsync(skipFailed: true);
            }
            catch (Exception)
            {
                // 通信できないときなど。次の確認でやり直すので知らせない
            }
        }
        if (readyUpdate is not { } ready || Settings.Updates.HasFailed(ready.Version)) return;
        if (UpdateBlocker() is not null || Installation.UserIdle < UpdateIdle) return;
        await InstallUpdateAsync(ready.Version, ready.Setup, showWindow: false);
    }

    /// <param name="fromWindow">ウィンドウのボタンから。版の横に出す状況は通知せず、入れ替えた後にウィンドウを開き直す</param>
    private async Task UpdateNowAsync(bool fromWindow)
    {
        if (updateBusy) return;
        try
        {
            if (!fromWindow) Notify("新しい版を確認しています");
            await FindUpdateAsync(skipFailed: false);
        }
        catch (Exception e)
        {
            ShowUpdateState(UpdateNote.CheckFailed);
            Notify($"新しい版を確認できませんでした（{e.Message}）");
            return;
        }
        if (readyUpdate is not { } ready)
        {
            if (!fromWindow) Notify($"v{Installation.Version} が最新です");
        }
        else if (UpdateBlocker() is { } blocker) Notify($"{blocker}から、もう一度選んでください");
        else await InstallUpdateAsync(ready.Version, ready.Setup, showWindow: fromWindow);
    }

    /// <summary>今は入れ替えられない理由。入れ替えられるときは null</summary>
    private string? UpdateBlocker()
    {
        if (state != State.Idle) return "録音や処理が終わって";
        // 認識モデルの取得を途中で止めると、初めからやり直しになる
        if (modelTask is { IsCompleted: false }) return "認識モデルの取得が終わって";
        // 設定や単語帳の、書きかけの内容を失わせない
        if (Application.OpenForms.Cast<Form>().Any(form => form != main && form.Visible)) return "開いている画面を閉じて";
        return null;
    }

    private async Task FindUpdateAsync(bool skipFailed)
    {
        updateBusy = true;
        updateItem.Enabled = false;
        nextUpdateCheck = DateTimeOffset.Now + UpdateInterval;
        ShowUpdateState(UpdateNote.Checking);
        var note = UpdateNote.None;
        try
        {
            // 途中で通信が止まったまま、次の確認ができなくなるのを防ぐ
            using var limit = new CancellationTokenSource(TimeSpan.FromMinutes(30));
            var update = await AppUpdate.FindAsync(downloadClient, Installation.Version, limit.Token);
            if (update is null) note = UpdateNote.Latest;
            if (update is null || skipFailed && Settings.Updates.HasFailed(update.Version)) return;
            var setup = await Task.Run(() => update.DownloadAsync(downloadClient, Settings.UpdateDirectory, limit.Token));
            readyUpdate = (update.Version, setup);
            updateItem.Text = $"v{update.Version} に更新する（今は v{Installation.Version}）";
        }
        finally
        {
            updateBusy = false;
            updateItem.Enabled = true;
            ShowUpdateState(note);
        }
    }

    private void ShowUpdateState(UpdateNote note) => main.ShowUpdate(note, readyUpdate?.Version);

    private async Task InstallUpdateAsync(Version version, string setup, bool showWindow)
    {
        // 入れ替える間に、録音を始めさせない
        state = State.Working;
        updateBusy = true;
        updateItem.Enabled = false;
        main.ShowRecordButton("更新しています…", recording: false, enabled: false);
        ShowUpdateState(UpdateNote.Installing);
        string reason;
        try
        {
            Settings.Updates.Begin(version);
            using var installer = Installation.Update(setup, showWindow);
            // うまく進めば、待つ間にインストーラーがこのアプリを終わらせる
            await installer.WaitForExitAsync();
            reason = $"番号 {installer.ExitCode}";
        }
        catch (Exception e)
        {
            reason = e.Message;
        }
        Settings.Updates.Finish(Installation.Version);
        // 記録できなかったときも、すぐには繰り返さない
        readyUpdate = null;
        updateBusy = false;
        updateItem.Enabled = true;
        updateItem.Text = $"更新を確認する（今は v{Installation.Version}）";
        Reset();
        ShowUpdateState(UpdateNote.InstallFailed);
        Notify($"v{version} に更新できませんでした（{reason}）");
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
            settings = new SettingsForm(choice, editChoice, SuspendHotkey, ResumeHotkey, ChangeHotkey, ChangeEditHotkey);
            settings.AIChanged += ShowAIState;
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
        updateTimer.Stop();
        tray.Visible = false;
        tray.Dispose();
        hotkey.Dispose();
        editHotkey.Dispose();
        editing?.Cancel();
        previewing?.Cancel();
        recorder.Cancel();
        // 認識の途中で解放すると落ちるので、そのときはプロセスの終了に任せる
        if (state != State.Working && preview.IsCompleted && recognizerTask is { IsCompletedSuccessfully: true }) recognizerTask.Result.Dispose();
        // 使っている途中でも、自分で終了したときは落ちた扱いにしない
        Settings.Gpu.End();
        base.ExitThreadCore();
    }
}
