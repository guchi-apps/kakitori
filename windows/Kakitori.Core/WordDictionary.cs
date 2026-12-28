using System.Globalization;
using System.Text;

namespace Kakitori.Core;

/// <param name="Word">入力したい表記</param>
/// <param name="Aliases">聞き取られ方。認識結果にこの表記が出たら Word に置き換える</param>
public sealed record DictionaryWord(string Word, IReadOnlyList<string> Aliases);

/// <summary>
/// 自分で登録した単語。置き換えの決まりと整形の指示の文面は、iOS 版の WordDictionary.swift・TextPolisher.swift と同じ。
/// 登録した単語は、整形と声の指示のたびに、選んだ提供元の API へ送る。
/// </summary>
public sealed class WordDictionary(string path, Protector protector)
{
    public const int Limit = 100;
    /// <summary>短い表記は無関係な語の一部まで置き換えるので、この長さ未満の聞き取られ方は使わない</summary>
    public const int MinimumAliasLength = 2;

    /// <summary>
    /// ファイルが無ければ空。あるのに読めないときは IOException にする。
    /// 空として扱うと、次の保存で登録済みの単語が消える。
    /// </summary>
    public List<DictionaryWord> Load()
    {
        if (!File.Exists(path)) return [];
        return ProtectedFile.Read<List<DictionaryWord>>(path, protector)
               ?? throw new IOException($"ファイルが壊れているか、このユーザーでは復号できません。開き直しても同じなら、{path} の名前を変えると作り直せます");
    }

    public void Save(IReadOnlyList<DictionaryWord> words) => ProtectedFile.Write(path, words, protector);

    /// <summary>「、」かカンマで区切った入力を、使える聞き取られ方だけの一覧にする</summary>
    public static List<string> ParseAliases(string text, string word) =>
        text.Split(['、', ',', '，'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Where(alias => IsUsable(alias) && alias != word)
            .Distinct()
            .ToList();

    /// <summary>
    /// 聞き取られ方を登録した単語に置き換える。先頭から1回だけ走査し、長い表記を優先する。
    /// 登録した単語そのものに一致した箇所は変えないので、単語の一部を聞き取られ方にしても二重にならない。
    /// </summary>
    public static string Apply(string text, IReadOnlyList<DictionaryWord> words)
    {
        // 同じ長さなら、登録した単語そのもの（置き換えない）を先にする
        var rules = words.Select(entry => (Pattern: entry.Word, Replacement: (string?)null))
            .Concat(words.SelectMany(entry => entry.Aliases.Where(IsUsable)
                .Select(alias => (Pattern: alias, Replacement: (string?)entry.Word))))
            .Where(rule => rule.Pattern.Length > 0)
            .OrderByDescending(rule => rule.Pattern.Length)
            .ThenBy(rule => rule.Replacement is null ? 0 : 1)
            .ToList();

        var result = new StringBuilder();
        var index = 0;
        while (index < text.Length)
        {
            // 単語そのものは大文字・小文字まで同じときだけ残す（聞き取られ方 "ai" → "AI" を効かせる）
            var match = rules.FirstOrDefault(rule =>
                string.Compare(text, index, rule.Pattern, 0, rule.Pattern.Length,
                               rule.Replacement is null ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase) == 0
                && IsWholeWord(text, index, index + rule.Pattern.Length));
            if (match.Pattern is null)
            {
                result.Append(text[index++]);
                continue;
            }
            result.Append(match.Replacement ?? match.Pattern);
            index += match.Pattern.Length;
        }
        return result.ToString();
    }

    /// <summary>整形の指示の末尾に足す一覧。単語が無ければ何も足さず、評価した指示のまま送る</summary>
    public static string PromptSection(IReadOnlyList<DictionaryWord> words, string tag = "transcript")
    {
        if (words.Count == 0) return "";
        var list = words.Select(entry => entry.Aliases.Count == 0
            ? $"- {entry.Word}"
            : $"- {entry.Word}（誤認識の例: {string.Join("、", entry.Aliases)}）");
        return $"\n\nユーザーの単語帳を以下に示します。{tag} に、この中の語を音声認識が聞き間違えたと分かる箇所があれば、"
               + "単語帳の表記にしてください。該当しない語を無理に当てはめたり、単語帳の語を足したりしないでください。\n"
               + string.Join("\n", list);
    }

    private static bool IsUsable(string alias) => new StringInfo(alias).LengthInTextElements >= MinimumAliasLength;

    /// <summary>英数字で始まる・終わる表記は、英単語の途中には一致させない（"ai" が "rain" に当たらないように）</summary>
    private static bool IsWholeWord(string text, int start, int end)
    {
        if (start > 0 && char.IsAsciiLetterOrDigit(text[start]) && char.IsAsciiLetterOrDigit(text[start - 1])) return false;
        return end >= text.Length || !char.IsAsciiLetterOrDigit(text[end - 1]) || !char.IsAsciiLetterOrDigit(text[end]);
    }
}
