namespace Kakitori.Core;

/// <summary>整え方。iOS 版の PolishMode と同じ3つ</summary>
public enum PolishMode
{
    /// <summary>口調を変えず、フィラーと言い直しだけを直す</summary>
    Talk,
    /// <summary>段落と箇条書きに分ける</summary>
    Memo,
    /// <summary>見出しに分けて書き直す</summary>
    Issue,
}

public static class PolishModes
{
    public static string Title(this PolishMode mode) => mode switch
    {
        PolishMode.Memo => "メモ",
        PolishMode.Issue => "Issue",
        _ => "会話",
    };

    public static string Prompt(this PolishMode mode) => Prompts.Read(mode switch
    {
        PolishMode.Memo => "memo.txt",
        PolishMode.Issue => "issue.txt",
        _ => "rules.txt",
    });
}

/// <summary>取り込んだ eval/prompts/ のプロンプト</summary>
internal static class Prompts
{
    public static string Read(string name)
    {
        using var stream = typeof(Prompts).Assembly.GetManifestResourceStream(name)
            ?? throw new InvalidOperationException($"プロンプトがありません: {name}");
        using var reader = new StreamReader(stream);
        // 改行コードは取得した環境で変わるので、評価した LF にそろえる
        return reader.ReadToEnd().ReplaceLineEndings("\n").Trim();
    }
}
