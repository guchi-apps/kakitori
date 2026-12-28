namespace Kakitori.Core;

/// <summary>整形と声の指示に使う AI の提供元</summary>
public enum AIProvider
{
    /// <summary>Claude API（自分の API キー）</summary>
    Claude,
    /// <summary>ChatGPT のプラン（Plus・Pro）の枠</summary>
    ChatGPT,
}

/// <summary>選んだ提供元を使うのに要るもの。準備ができていなくても、もう一方へは切り替えない（文の送り先が黙って変わるため）</summary>
public abstract record AIAccess
{
    public sealed record Claude(string? ApiKey) : AIAccess
    {
        public override string Name => "Claude";
        public override string? MissingNotice => string.IsNullOrEmpty(ApiKey) ? "APIキーが未設定のため" : null;
    }

    public sealed record ChatGPT(ChatGPTAccount Account) : AIAccess
    {
        public override string Name => "ChatGPT";
        public override string? MissingNotice => Account.IsLoggedIn ? null : "ChatGPT にログインしていないため";
    }

    public abstract string Name { get; }

    // record の既定の表示は全項目を並べるので、キーが例外やログに出ないようにする
    public sealed override string ToString() => Name;

    /// <summary>使う準備ができていない理由。できていれば null</summary>
    public abstract string? MissingNotice { get; }
}

/// <summary>AI を使えなかった理由。文・指示・キー・トークンは含めない</summary>
public sealed class AIException(string notice, string? editNotice = null) : Exception(notice)
{
    public string Notice => Message;
    /// <summary>選んだ文への指示に応えられなかったときに出す文</summary>
    public string EditNotice { get; } = editNotice ?? $"{notice}、変えていません";

    public static AIException Timeout() => new("整形が時間切れのため", "時間切れのため、変えていません");
    public static AIException Network() => new("通信できないため");
    public static AIException BadResponse() => new("整形できなかったため", "できなかったため、変えていません");
    public static AIException Unclear() =>
        new("整形できなかったため", "指示が分からなかったため、変えていません。もう一度話してください");
    public static AIException NeedsLogin() => new("ChatGPT のログインが切れたため");
    public static AIException Http(int status) => new($"APIエラー（{status}）のため");
}
