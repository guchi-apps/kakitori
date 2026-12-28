namespace Kakitori.Core;

/// <param name="Text">入力した文</param>
/// <param name="Raw">単語帳や整形で文が変わったときの認識結果。変わっていなければ null</param>
public sealed record HistoryEntry(Guid Id, DateTimeOffset Date, string Text, string? Raw);

/// <summary>
/// 入力した文の履歴。この PC の中にだけ置き、外部へは送らない。
/// 1件1ファイルで、ファイル名は「ミリ秒の時刻-ID.bin」。名前の順が、そのまま新旧の順になる。
/// </summary>
public sealed class History(string directory, Protector protector)
{
    public const int Limit = 500;

    private string OffPath => Path.Combine(directory, "off");

    /// <summary>入力した文を残すか。オフにしても、残っている文は消さない</summary>
    public bool Enabled
    {
        get => !File.Exists(OffPath);
        set
        {
            Directory.CreateDirectory(directory);
            if (value) File.Delete(OffPath);
            else File.WriteAllText(OffPath, "");
        }
    }

    /// <summary>入力した文を残す。保存できなくても入力は続けられるように、例外にせず false を返す</summary>
    public bool Add(string text, string raw, DateTimeOffset date)
    {
        if (!Enabled || text.Length == 0) return true;
        var entry = new HistoryEntry(Guid.NewGuid(), date, text, raw == text ? null : raw);
        try
        {
            var name = $"{date.ToUnixTimeMilliseconds():D13}-{entry.Id}.bin";
            ProtectedFile.Write(Path.Combine(directory, name), entry, protector);
            foreach (var old in Files().SkipLast(Limit)) File.Delete(old);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>新しい順。読めないファイルは飛ばす</summary>
    public List<HistoryEntry> Load() =>
        Files().Reverse().Select(path => ProtectedFile.Read<HistoryEntry>(path, protector)).OfType<HistoryEntry>().ToList();

    public void Delete(Guid id)
    {
        if (Directory.Exists(directory))
            foreach (var path in Directory.GetFiles(directory, $"*-{id}.bin")) File.Delete(path);
    }

    /// <summary>読めないファイルと、書きかけのファイルも消す</summary>
    public void DeleteAll()
    {
        if (!Directory.Exists(directory)) return;
        foreach (var path in Directory.GetFiles(directory).Where(path => path != OffPath)) File.Delete(path);
    }

    /// <summary>古い順</summary>
    private IEnumerable<string> Files() =>
        Directory.Exists(directory) ? Directory.GetFiles(directory, "*.bin").Order(StringComparer.Ordinal) : [];
}
