using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Kakitori.Core;
using Xunit;

namespace Kakitori.Tests;

public class CoreTests
{
    private sealed class Stub(HttpStatusCode status, string body) : HttpMessageHandler
    {
        public string? Sent { get; private set; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            if (request.Content is not null) Sent = await request.Content.ReadAsStringAsync(token);
            return new HttpResponseMessage(status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        }
    }

    private static string Reply(string text, string stopReason = "end_turn") =>
        JsonSerializer.Serialize(new { content = new[] { new { type = "text", text } }, stop_reason = stopReason });

    private static Task<PolishResult> Polish(Stub stub, string? key = "test-key", DictionaryWord[]? words = null) =>
        new TextPolisher(new HttpClient(stub)).PolishAsync("えーと明日行きます", PolishMode.Talk, words ?? [], new AIAccess.Claude(key));

    [Theory]
    [InlineData("MSDEVLineSelect", null, true)]
    [InlineData("VisualStudioEditorOperationsLineCutCopyClipboardTag", null, true)]
    [InlineData("UnicodeText", "{\"isFromEmptySelection\":true}", true)]
    [InlineData("UnicodeText", "{\"isFromEmptySelection\":false}", false)]
    [InlineData("UnicodeText", null, false)]
    public void 選ばずに行をコピーしたことを目印で見分ける(string format, string? data, bool expected) =>
        Assert.Equal(expected, LineCopy.IsWholeLine([format], data is null ? null : System.Text.Encoding.Unicode.GetBytes(data)));

    [Fact]
    public async Task 本文をタグで包んで送り_整えた文を返す()
    {
        var stub = new Stub(HttpStatusCode.OK, Reply(" 明日行きます。\n"));
        Assert.Equal(new PolishResult("明日行きます。"), await Polish(stub));

        using var sent = JsonDocument.Parse(stub.Sent!);
        Assert.Equal("<transcript>えーと明日行きます</transcript>",
                     sent.RootElement.GetProperty("messages")[0].GetProperty("content").GetString());
        Assert.Equal(PolishMode.Talk.Prompt(), sent.RootElement.GetProperty("system").GetString());
    }

    [Fact]
    public async Task 登録した単語を指示の末尾に足す()
    {
        var stub = new Stub(HttpStatusCode.OK, Reply("明日行きます。"));
        await Polish(stub, words: [new("カキトリ", ["書き鳥", "柿取り"]), new("サンプル", [])]);

        using var sent = JsonDocument.Parse(stub.Sent!);
        var system = sent.RootElement.GetProperty("system").GetString()!;
        Assert.StartsWith(PolishMode.Talk.Prompt() + "\n\nユーザーの単語帳", system);
        Assert.EndsWith("\n- カキトリ（誤認識の例: 書き鳥、柿取り）\n- サンプル", system);
    }

    [Fact]
    public async Task 入力する内容が無ければ空文字() =>
        Assert.Equal("", (await Polish(new Stub(HttpStatusCode.OK, Reply("<empty>")))).Text);

    [Theory]
    [InlineData(HttpStatusCode.OK, "max_tokens")]
    [InlineData(HttpStatusCode.Unauthorized, "end_turn")]
    [InlineData(HttpStatusCode.InternalServerError, "end_turn")]
    public async Task 整えられないときは認識結果のまま理由を返す(HttpStatusCode status, string stopReason)
    {
        var result = await Polish(new Stub(status, Reply("途中", stopReason)));
        Assert.Equal("えーと明日行きます", result.Text);
        Assert.NotNull(result.Notice);
    }

    [Fact]
    public async Task キーが無ければ送らない()
    {
        var stub = new Stub(HttpStatusCode.OK, Reply("整えた"));
        var result = await Polish(stub, key: null);
        Assert.Equal("えーと明日行きます", result.Text);
        Assert.Null(stub.Sent);
    }

    [Theory]
    [InlineData(0, 3)]
    [InlineData(700, 8)]
    [InlineData(100_000, 15)]
    public void 打ち切り時間は文の長さで延びる(int characters, int seconds) =>
        Assert.Equal(TimeSpan.FromSeconds(seconds), TextPolisher.TimeLimit(AIProvider.Claude, characters));

    [Fact]
    public void プロンプトは3つとも読める() =>
        Assert.All(Enum.GetValues<PolishMode>(), mode => Assert.Contains("<transcript>", mode.Prompt()));

    [Fact]
    public void 無音と短すぎる録音は声なしにする()
    {
        Assert.False(Audio.HasSpeech(new float[Audio.SampleRate]));
        Assert.False(Audio.HasSpeech(Enumerable.Repeat(0.5f, 100).ToArray()));
        Assert.True(Audio.HasSpeech(Enumerable.Repeat(0.5f, Audio.SampleRate).ToArray()));
        Assert.Equal([0.5f, -1f], Audio.ToSamples([0x00, 0x40, 0x00, 0x80]));
    }

    private static string Release(string tag, string body = "setup", string name = AppUpdate.AssetName,
                                  string host = "https://github.com/guchi-apps/kakitori/releases/download/", string? digest = null) =>
        JsonSerializer.Serialize(new
        {
            tag_name = tag,
            assets = new[]
            {
                new
                {
                    name, size = body.Length, browser_download_url = $"{host}{tag}/{name}",
                    digest = digest ?? "sha256:" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(body))).ToLowerInvariant(),
                },
            },
        });

    private static Task<AppUpdate?> Find(string release) =>
        AppUpdate.FindAsync(new HttpClient(new Stub(HttpStatusCode.OK, release)), new Version(0, 20, 0));

    [Fact]
    public async Task 照合できる新しい版だけを更新の対象にする()
    {
        Assert.Equal(new Version(0, 21, 0), (await Find(Release("v0.21.0")))?.Version);
        Assert.NotNull(await Find(Release("v0.100.0")));
        Assert.Null(await Find(Release("v0.20.0")));
        Assert.Null(await Find(Release("v0.9.0")));
        Assert.Null(await Find(Release("v0.21.0", name: "other.exe")));
        Assert.Null(await Find(Release("v0.21.0", host: "https://example.invalid/")));
        Assert.Null(await Find(Release("v0.21.0", digest: "")));
    }

    [Fact]
    public async Task 更新は照合できたものだけを残し_前の版と壊れたものは置き換える()
    {
        var directory = Directory.CreateTempSubdirectory().FullName;
        try
        {
            File.WriteAllText(Path.Combine(directory, "kakitori-setup-0.20.0.exe"), "old");
            File.WriteAllText(Path.Combine(directory, "kakitori-setup-0.21.0.exe"), "broken");
            var update = (await Find(Release("v0.21.0")))!;
            var path = await update.DownloadAsync(new HttpClient(new Stub(HttpStatusCode.OK, "setup")), directory);
            Assert.Equal("setup", File.ReadAllText(path));
            Assert.Equal([path], Directory.GetFiles(directory));

            // 取得済みなら通信しない
            Assert.Equal(path, await update.DownloadAsync(new HttpClient(new Stub(HttpStatusCode.NotFound, "")), directory));

            File.Delete(path);
            await Assert.ThrowsAsync<InvalidDataException>(
                () => update.DownloadAsync(new HttpClient(new Stub(HttpStatusCode.OK, "other")), directory));
            Assert.Empty(Directory.GetFiles(directory));
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public void 更新の結果は1回だけ返し_失敗した版を覚える()
    {
        var directory = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var (old, next) = (new Version(0, 20, 0), new Version(0, 21, 0));
            var record = new UpdateRecord(directory);
            Assert.Equal(UpdateOutcome.None, record.Finish(old));

            record.Begin(next);
            Assert.Equal(UpdateOutcome.Failed, record.Finish(old));
            Assert.Equal(UpdateOutcome.None, record.Finish(old));
            Assert.True(record.HasFailed(next));
            Assert.False(record.HasFailed(new Version(0, 22, 0)));

            record.Begin(next);
            Assert.Equal(UpdateOutcome.Updated, record.Finish(next));
            Assert.False(record.HasFailed(next));
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public void 更新の記録を使えなくても例外にせず_その版は自動で入れ直さない()
    {
        var directory = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var (old, next) = (new Version(0, 20, 0), new Version(0, 21, 0));
            var record = new UpdateRecord(directory);
            record.Begin(next);
            using (File.Open(Path.Combine(directory, "pending.txt"), FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                Assert.Equal(UpdateOutcome.None, record.Finish(old));
                Assert.True(record.HasFailed(next));
            }
            // 読めるようになれば、次の起動で結果が分かる
            Assert.True(record.HasFailed(next));
            Assert.Equal(UpdateOutcome.Failed, record.Finish(old));
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task モデルは照合できたときだけ残す(bool matches)
    {
        var directory = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes("model")));
            var model = new SpeechModel("m.bin", new Uri("https://example.invalid/m.bin"), 5,
                                        matches ? hash : new string('0', 64));
            var client = new HttpClient(new Stub(HttpStatusCode.OK, "model"));

            if (matches) Assert.Equal("model", File.ReadAllText(await model.EnsureAsync(client, directory)));
            else await Assert.ThrowsAsync<InvalidDataException>(() => model.EnsureAsync(client, directory));

            Assert.Equal(matches ? 1 : 0, Directory.GetFiles(directory).Length);
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }
}

public class GpuGuardTests : IDisposable
{
    private readonly string directory = Directory.CreateTempSubdirectory().FullName;

    public void Dispose() => Directory.Delete(directory, recursive: true);

    [Fact]
    public void GPUの途中で終わっていたら次からCPUにする()
    {
        new GpuGuard(directory).Begin();

        var next = new GpuGuard(directory);
        Assert.True(next.DisableAfterCrash());
        Assert.False(next.Enabled);
        Assert.False(next.DisableAfterCrash());

        next.Enabled = true;
        Assert.True(new GpuGuard(directory).Enabled);
    }

    [Fact]
    public void 使い終わっていればGPUのままにする()
    {
        var guard = new GpuGuard(directory);
        guard.Begin();
        guard.End();
        Assert.False(guard.DisableAfterCrash());
        Assert.True(guard.Enabled);
    }

    [Fact]
    public void 時間の記録は新しい500行だけ残す()
    {
        var path = Path.Combine(directory, "timings.txt");
        File.WriteAllLines(path, Enumerable.Repeat("old", 600));
        new TimingLog(path).Add("文字起こし", "GPU", TimeSpan.FromSeconds(1.23), TimeSpan.FromSeconds(6));

        var lines = File.ReadAllLines(path);
        Assert.Equal(500, lines.Length);
        Assert.EndsWith("\t文字起こし\tGPU\t1.2秒\t録音 6.0秒", lines[^1]);
    }

    [Fact]
    public void ショートカットキーは表記と保存した形から戻せる()
    {
        Assert.Equal("Ctrl+Alt+Space", HotkeyChoice.Default.Title);
        Assert.Equal("右Alt+Space", HotkeyChoice.EditDefault.Title);
        Assert.Equal(HotkeyChoice.EditDefault, HotkeyChoice.Parse(HotkeyChoice.EditDefault + "\n"));
        var choice = new HotkeyChoice(0x78, Control: true, Alt: false, Shift: true);
        Assert.Equal("Ctrl+Shift+F9", choice.Title);
        Assert.Equal(choice, HotkeyChoice.Parse(choice.ToString()));
    }

    [Theory]
    [InlineData("")]
    [InlineData("abc")]
    [InlineData("0:65")] // 修飾キーなし
    [InlineData("4:65")] // Shift だけ
    [InlineData("1:86")] // Ctrl+V は貼り付けに使う
    [InlineData("1:67")] // Ctrl+C
    [InlineData("3:17")] // 修飾キーだけ
    [InlineData("9:65")] // 右Alt の指定だけで Alt が無い
    public void 使えないショートカットキーは読まない(string text) => Assert.Null(HotkeyChoice.Parse(text));

    [Theory]
    [InlineData(0x41, false, false, "Ctrl か Alt")] // A だけ
    [InlineData(0xBA, true, false, "このキーは使えません")] // 記号のキー
    [InlineData(0x56, true, false, "Ctrl+A・C・V・X・Z")] // Ctrl+V
    public void 使えないショートカットキーは理由が出る(int key, bool control, bool alt, string reason) =>
        Assert.Contains(reason, new HotkeyChoice(key, control, alt, Shift: false).Problem);

    [Fact]
    public void 指示のキーは録音のキーと重ならない()
    {
        var altSpace = new HotkeyChoice(0x20, Control: false, Alt: true, Shift: false);
        Assert.True(altSpace.Overlaps(HotkeyChoice.EditDefault));
        Assert.False(HotkeyChoice.Default.Overlaps(HotkeyChoice.EditDefault));

        Assert.Equal(HotkeyChoice.EditDefault, HotkeyChoice.ForEdit(HotkeyChoice.Default, null));
        Assert.Equal(HotkeyChoice.EditFallback, HotkeyChoice.ForEdit(altSpace, null));
        Assert.Equal(HotkeyChoice.EditFallback, HotkeyChoice.ForEdit(HotkeyChoice.Default, HotkeyChoice.EditFallback));
        Assert.Equal(HotkeyChoice.EditDefault, HotkeyChoice.ForEdit(HotkeyChoice.EditFallback, HotkeyChoice.EditFallback));
    }

    [Fact]
    public void 声の大きさは無音が0で大きい音が1()
    {
        Assert.Equal(0, Audio.Level(Array.Empty<byte>()));
        Assert.Equal(0, Audio.Level(new byte[3200]));
        // 振幅が約半分の矩形波
        var loud = Enumerable.Range(0, 1600).SelectMany(_ => new byte[] { 0x00, 0x40 }).ToArray();
        Assert.Equal(1, Audio.Level(loud));
    }
}

public class LivePreviewTests
{
    private static float[] Voice(double seconds) =>
        Enumerable.Repeat(0.5f, (int)(Audio.SampleRate * seconds)).ToArray();

    private static float[] Silence(double seconds) => new float[(int)(Audio.SampleRate * seconds)];

    /// <summary>渡された長さ（秒）を文字にする認識の代わり</summary>
    private static LivePreview Preview() => new((samples, _) =>
        Task.FromResult($"[{Math.Round((double)samples.Length / Audio.SampleRate)}]"));

    [Fact]
    public async Task 切れ目で確定して_続きだけを認識する()
    {
        var preview = Preview();
        float[] all = [.. Voice(2), .. Silence(0.8), .. Voice(3)];
        Assert.Equal("[2][3]", await preview.UpdateAsync(all, default));
        // 無音の真ん中の近くで切る
        Assert.InRange(preview.Position, Audio.SampleRate * 2, Audio.SampleRate * 3);

        float[] longer = [.. all, .. Voice(1)];
        Assert.Equal("[2][4]", await preview.UpdateAsync(longer[preview.Position..], default));
    }

    [Fact]
    public async Task 切れ目が無くても長ければ区切る()
    {
        var preview = Preview();
        await preview.UpdateAsync(Voice(20), default);
        Assert.InRange(preview.Position, Audio.SampleRate * 12, Audio.SampleRate * 15);
    }

    [Fact]
    public async Task 無音と短い音声は認識しない()
    {
        var preview = new LivePreview((_, _) => throw new InvalidOperationException());
        Assert.Equal("", await preview.UpdateAsync(Voice(0.5), default));
        Assert.Equal("", await preview.UpdateAsync(Silence(3), default));
    }

    [Fact]
    public async Task 打ち切ったら文を確定しない()
    {
        using var source = new CancellationTokenSource();
        var preview = new LivePreview((_, _) =>
        {
            source.Cancel();
            return Task.FromResult("途中");
        });
        float[] all = [.. Voice(2), .. Silence(1)];
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => preview.UpdateAsync(all, source.Token));
        Assert.Equal(0, preview.Position);
    }

    [Fact]
    public void 文字ごとに折り返して末尾の行を返す()
    {
        Assert.Equal(["うえ", "おか", "きく"], TextWrap.LastLines("あいうえおかきく", 2, _ => 1, 3));
        Assert.Empty(TextWrap.LastLines("", 2, _ => 1, 3));
    }
}
