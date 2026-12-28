using System.Security.Cryptography;
using System.Text;
using Kakitori.Core;
using Xunit;

namespace Kakitori.Tests;

public class StorageTests : IDisposable
{
    /// <summary>DPAPI の代わり。先頭の印が無いデータは、別のユーザーのデータと同じく読めない</summary>
    private static readonly Protector Fake = new(
        data => [0xFF, .. data.Select(value => (byte)(value ^ 0x5A))],
        data => data is [0xFF, ..] ? data[1..].Select(value => (byte)(value ^ 0x5A)).ToArray() : throw new CryptographicException());

    private static readonly DateTimeOffset Start = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);

    private readonly string directory = Directory.CreateTempSubdirectory().FullName;

    public void Dispose() => Directory.Delete(directory, recursive: true);

    [Fact]
    public void 履歴は新しい順に読め_変わった文だけ認識結果を持つ()
    {
        var history = new History(directory, Fake);
        Assert.True(history.Add("same", "same", Start));
        Assert.True(history.Add("明日行きます。", "えーと明日行きます", Start.AddSeconds(1)));
        Assert.True(history.Add("", "えーと", Start.AddSeconds(2)));

        var entries = history.Load();
        Assert.Equal(["明日行きます。", "same"], entries.Select(entry => entry.Text));
        Assert.Equal(["えーと明日行きます", null], entries.Select(entry => entry.Raw));
        Assert.All(Directory.GetFiles(directory), path => Assert.DoesNotContain("same", File.ReadAllText(path, Encoding.Latin1)));
    }

    [Fact]
    public void 上限を超えたら古い履歴から消す()
    {
        var history = new History(directory, Fake);
        for (var i = 0; i < History.Limit + 2; i++) history.Add($"{i}", "raw", Start.AddSeconds(i));

        var entries = history.Load();
        Assert.Equal(History.Limit, entries.Count);
        Assert.Equal("2", entries[^1].Text);
    }

    [Fact]
    public void 履歴をオフにすると残さず_残っている文は消さない()
    {
        var history = new History(directory, Fake);
        history.Add("前", "前", Start);
        history.Enabled = false;
        history.Add("後", "後", Start.AddSeconds(1));
        Assert.Equal("前", Assert.Single(new History(directory, Fake).Load()).Text);

        history.DeleteAll();
        Assert.False(new History(directory, Fake).Enabled);
        history.Enabled = true;
        Assert.True(history.Enabled);
        Assert.Empty(history.Load());
    }

    [Fact]
    public void 履歴は選んだ1件だけ消せ_読めないファイルは飛ばす()
    {
        var history = new History(directory, Fake);
        history.Add("残す", "残す", Start);
        history.Add("消す", "消す", Start.AddSeconds(1));
        File.WriteAllText(Path.Combine(directory, "0000000000000-broken.bin"), "broken");

        history.Delete(history.Load()[0].Id);
        Assert.Equal("残す", Assert.Single(history.Load()).Text);
        history.DeleteAll();
        Assert.Empty(Directory.GetFiles(directory));
    }

    [Fact]
    public void まだ何も保存していなくても使える()
    {
        var missing = Path.Combine(directory, "missing");
        var history = new History(missing, Fake);
        Assert.True(history.Enabled);
        Assert.Empty(history.Load());
        history.Delete(Guid.NewGuid());
        history.DeleteAll();
        Assert.Empty(new WordDictionary(Path.Combine(missing, "words.bin"), Fake).Load());
    }

    [Fact]
    public void 履歴を保存できなくても例外にしない()
    {
        var file = Path.Combine(directory, "file");
        File.WriteAllText(file, "");
        Assert.False(new History(file, Fake).Add("文", "文", Start));

        var broken = new Protector(_ => throw new CryptographicException(), data => data);
        Assert.False(new History(directory, broken).Add("文", "文", Start));
    }

    [Fact]
    public void 単語帳は保存した内容を読め_読めないファイルは空にしない()
    {
        var path = Path.Combine(directory, "words.bin");
        new WordDictionary(path, Fake).Save([new("カキトリ", ["書き鳥"]), new("サンプル", [])]);

        var words = new WordDictionary(path, Fake).Load();
        Assert.Equal(["カキトリ", "サンプル"], words.Select(entry => entry.Word));
        Assert.Equal(["書き鳥"], words[0].Aliases);

        File.WriteAllText(path, "broken");
        Assert.Throws<IOException>(() => new WordDictionary(path, Fake).Load());
    }

    [Theory]
    // 聞き取られ方を置き換える。長い表記を優先する
    [InlineData("書き鳥と書き鳥屋", "カキトリとカキトリ屋さん")]
    // 登録した単語そのものは変えない（一部が聞き取られ方でも二重にならない）
    [InlineData("東京サンプル", "東京サンプル")]
    [InlineData("サンプル", "東京サンプル")]
    // 大文字・小文字を区別せず、英単語の途中には当てない
    [InlineData("Ai と rain と ai2 とaiです", "AI と rain と ai2 とAIです")]
    // 1文字の聞き取られ方は使わない
    [InlineData("絵", "絵")]
    [InlineData("", "")]
    public void 聞き取られ方を単語に置き換える(string text, string expected)
    {
        DictionaryWord[] words =
        [
            new("カキトリ", ["書き鳥", "絵"]), new("カキトリ屋さん", ["書き鳥屋"]),
            new("東京サンプル", ["サンプル"]), new("AI", ["ai"]),
        ];
        Assert.Equal(expected, WordDictionary.Apply(text, words));
    }

    [Fact]
    public void 聞き取られ方の入力は区切って使えるものだけにする() =>
        Assert.Equal(["書き鳥", "柿取り"], WordDictionary.ParseAliases(" 書き鳥、柿取り, 鳥、、カキトリ、書き鳥", "カキトリ"));
}
