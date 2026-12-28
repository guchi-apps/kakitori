using System.Globalization;
using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Kakitori.Core;

/// <summary>入力する文。整えられなかったときは認識結果のままで、Notice に理由が入る</summary>
public sealed record PolishResult(string Text, string? Notice = null);

public enum EditKind
{
    /// <summary>直した文。全部消す指示では空文字</summary>
    Rewrite,
    /// <summary>質問への答え</summary>
    Answer,
    /// <summary>応えられなかった理由</summary>
    Failed,
}

/// <summary>選んだ文への指示の結果。元の文はまだ変えていない</summary>
public sealed record EditResult(EditKind Kind, string Text);

/// <summary>
/// 認識結果を整える・選んだ文を指示のとおりに直す。リクエストの形・打ち切り時間・応答の読み方は iOS 版の TextPolisher.swift と同じ。
/// 話した内容・選んだ文・応答・単語・API キー・トークンは、ログにもエラーにも含めない。
/// 打ち切りはここで行うので、client の Timeout は無制限にしておく。
/// </summary>
public sealed partial class TextPolisher(HttpClient client)
{
    public const string ClaudeModel = "claude-sonnet-5-6";
    public const string ChatGPTModel = "gpt-6-luna";
    /// <summary>声で指示できる長さ</summary>
    public const int EditLimit = 6000;
    private const int MaxTokens = 4096;
    /// <summary>プロンプトの決まりで、入力する内容が無いことを表す出力</summary>
    private const string EmptyOutput = "<empty>";
    /// <summary>edit.txt の決まりで、指示の意味が取れないことを表す出力</summary>
    private const string UnclearOutput = "<unclear>";
    /// <summary>edit.txt の決まりで、質問への答えの目印</summary>
    private const string AnswerMark = "<answer>";

    /// <summary>ChatGPT は書き出しが遅いので長く待つ（計測は eval/README.md）</summary>
    public static TimeSpan TimeLimit(AIProvider provider, int characters)
    {
        var (minimum, maximum, perSecond) = provider == AIProvider.ChatGPT ? (6, 40, 40.0) : (3, 15, 100.0);
        return TimeSpan.FromSeconds(Math.Clamp(minimum + (characters - 200) / perSecond, minimum, maximum));
    }

    /// <summary>失敗しても文は変わらず、途中でやめられるので、整形より長めに待つ</summary>
    public static TimeSpan EditTimeLimit(AIProvider provider, int characters)
    {
        var (maximum, perSecond) = provider == AIProvider.ChatGPT ? (130, 50.0) : (60, 100.0);
        return TimeSpan.FromSeconds(Math.Min(10 + characters / perSecond, maximum));
    }

    /// <summary>見た目の文字数（改行を除く）</summary>
    public static int CountCharacters(string text) =>
        new StringInfo(text.Replace("\r", "").Replace("\n", "")).LengthInTextElements;

    public async Task<PolishResult> PolishAsync(string transcript, PolishMode mode, IReadOnlyList<DictionaryWord> words,
                                                AIAccess access, CancellationToken cancellationToken = default)
    {
        if (access.MissingNotice is { } missing) return new(transcript, missing);
        try
        {
            var text = await CompleteAsync(mode.Prompt() + WordDictionary.PromptSection(words),
                                           $"<transcript>{transcript}</transcript>",
                                           TimeLimit(ProviderOf(access), transcript.Length), MaxTokens, access,
                                           cancellationToken);
            return new(text == EmptyOutput ? "" : text);
        }
        catch (AIException e)
        {
            return new(transcript, e.Notice);
        }
    }

    /// <summary>選んだ文を指示のとおりに直すか、質問に答える。取り消したときは OperationCanceledException</summary>
    public async Task<EditResult> EditAsync(string selection, string instruction, IReadOnlyList<DictionaryWord> words,
                                            AIAccess access, CancellationToken cancellationToken = default)
    {
        if (access.MissingNotice is { } missing) return new(EditKind.Failed, $"{missing}、変えていません");
        try
        {
            // 前後の空白と改行は応答から落ちるので、外して送り、元のとおりに付け直す
            var core = selection.Trim();
            var start = selection.IndexOf(core, StringComparison.Ordinal);
            var (head, tail) = (selection[..start], selection[(start + core.Length)..]);
            var newLine = core.Contains("\r\n") ? "\r\n" : "\n";
            // 文字数はモデルに数えさせると間違えるので、ここで数えて渡す
            var message = $"<selection>{core.ReplaceLineEndings("\n")}</selection>\n<count>{CountCharacters(core)}</count>\n"
                          + $"<instruction>{instruction}</instruction>";
            // 全部書き直すと1文字あたり1.3トークンほど使う。足りないと途中で切れるので、余裕を持たせる
            var maxTokens = Math.Max(MaxTokens, 2048 + selection.Length * 2);
            var text = await CompleteAsync(Prompts.Read("edit.txt") + WordDictionary.PromptSection(words, "instruction"),
                                           message, EditTimeLimit(ProviderOf(access), selection.Length), maxTokens, access,
                                           cancellationToken);
            if (text.Contains(UnclearOutput)) throw AIException.Unclear();
            if (text.StartsWith(AnswerMark, StringComparison.Ordinal))
            {
                var answer = RemoveStrayTag(text[AnswerMark.Length..].Replace("</answer>", "").Trim(), selection);
                return answer.Length > 0 ? new(EditKind.Answer, answer) : throw AIException.BadResponse();
            }
            // 消す指示なら <empty> が返る決まりなので、本当に空の応答で文を消さない
            if (text.Length == 0) throw AIException.BadResponse();
            return new(EditKind.Rewrite, text == EmptyOutput ? "" : head + text.ReplaceLineEndings(newLine) + tail);
        }
        catch (AIException e)
        {
            return new(EditKind.Failed, e.EditNotice);
        }
    }

    [GeneratedRegex("</[A-Za-z_]+>$")]
    private static partial Regex ClosingTag();

    /// <summary>答えの末尾に残った、対になる開きタグの無い閉じタグを外す。選んだ文にあるタグは残す</summary>
    private static string RemoveStrayTag(string answer, string selection)
    {
        var match = ClosingTag().Match(answer);
        if (!match.Success) return answer;
        var opening = "<" + match.Value[2..^1];
        if (selection.Contains(match.Value) || selection.Contains(opening) || answer[..match.Index].Contains(opening))
            return answer;
        return answer[..match.Index].Trim();
    }

    private static AIProvider ProviderOf(AIAccess access) =>
        access is AIAccess.ChatGPT ? AIProvider.ChatGPT : AIProvider.Claude;

    private async Task<string> CompleteAsync(string system, string message, TimeSpan limit, int maxTokens,
                                             AIAccess access, CancellationToken cancellationToken)
    {
        try
        {
            var text = access switch
            {
                AIAccess.Claude claude =>
                    await CompleteWithClaudeAsync(system, message, limit, maxTokens, claude.ApiKey!, cancellationToken),
                AIAccess.ChatGPT chatGPT =>
                    await CompleteWithChatGPTAsync(system, message, limit, chatGPT.Account, cancellationToken),
                _ => throw new ArgumentOutOfRangeException(nameof(access)),
            };
            return text.Trim();
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw AIException.Timeout();
        }
        catch (Exception e) when (e is HttpRequestException or IOException)
        {
            throw AIException.Network();
        }
        catch (Exception e) when (e is JsonException or FormatException)
        {
            // FormatException はキーに改行など、ヘッダーに使えない文字があるとき
            throw AIException.BadResponse();
        }
    }

    private async Task<string> CompleteWithClaudeAsync(string system, string message, TimeSpan limit, int maxTokens,
                                                       string apiKey, CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, "https://api.anthropic.com/v1/messages");
        request.Headers.Add("x-api-key", apiKey);
        request.Headers.Add("anthropic-version", "2023-06-01");
        request.Content = JsonContent.Create(new
        {
            model = ClaudeModel,
            max_tokens = maxTokens,
            output_config = new { effort = "low" },
            system,
            messages = new[] { new { role = "user", content = message } },
        });
        var (status, body) = await SendAsync(request, limit, cancellationToken);
        if (status == HttpStatusCode.Unauthorized) throw new AIException("APIキーが正しくないため");
        if (status != HttpStatusCode.OK) throw AIException.Http((int)status);
        var response = JsonSerializer.Deserialize<ClaudeResponse>(body);
        // 途中で切れた応答は使わない
        if (response?.StopReason != "end_turn" || response.Content is null) throw AIException.BadResponse();
        return string.Concat(response.Content.Where(block => block.Type == "text").Select(block => block.Text));
    }

    private async Task<string> CompleteWithChatGPTAsync(string system, string message, TimeSpan limit,
                                                        ChatGPTAccount account, CancellationToken cancellationToken)
    {
        var token = await account.GetTokenAsync(cancellationToken: cancellationToken);
        var (status, body) = await RequestAsync(token);
        // 期限内でも使えなくなることがある。更新して1回だけやり直し、それでも 401 ならログインが切れた扱いにする
        if (status == HttpStatusCode.Unauthorized)
        {
            token = await account.GetTokenAsync(rejected: token, cancellationToken);
            (status, body) = await RequestAsync(token);
        }
        if (status == HttpStatusCode.Unauthorized) await account.RejectAsync(token);
        if (status != HttpStatusCode.OK) throw PlanFailure(ChatGPTAccount.ErrorCode(body), status);
        return ReadStream(body);

        async Task<(HttpStatusCode, string)> RequestAsync(string accessToken)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, $"{ChatGPTAccount.Resource}/responses");
            request.Headers.Authorization = new("Bearer", accessToken);
            // store: false と stream: true が必須で、出力の長さの上限は指定できない
            request.Content = JsonContent.Create(new
            {
                model = ChatGPTModel,
                reasoning = new { effort = "none" },
                instructions = system,
                input = new[] { new { role = "user", content = message } },
                store = false,
                stream = true,
            });
            return await SendAsync(request, limit, cancellationToken);
        }
    }

    /// <summary>Responses API の SSE を読む。完了の印が無い応答は、途中で切れている</summary>
    private static string ReadStream(string body)
    {
        var text = "";
        foreach (var line in body.Split('\n').Where(line => line.StartsWith("data:", StringComparison.Ordinal)))
        {
            StreamEvent? item;
            try
            {
                item = JsonSerializer.Deserialize<StreamEvent>(line[5..]);
            }
            catch (JsonException)
            {
                continue;
            }
            switch (item?.Type)
            {
                case "response.output_text.delta": text += item.Delta; break;
                case "response.completed": return text;
                case "response.incomplete": throw AIException.BadResponse();
                case "response.failed" or "error":
                    throw PlanFailure(item.Response?.Error?.Code ?? item.Error?.Code ?? item.Code, HttpStatusCode.OK);
            }
        }
        throw AIException.BadResponse();
    }

    private static AIException PlanFailure(string? code, HttpStatusCode status) => (code, status) switch
    {
        ("subscription_sharing_usage_limit_exceeded", _) => new("ChatGPT の利用枠を使い切ったため"),
        ("subscription_sharing_user_not_eligible", _) or (_, HttpStatusCode.Forbidden) =>
            new("このアカウントでは ChatGPT のプランの枠を使えないため"),
        (_, HttpStatusCode.Unauthorized) => AIException.NeedsLogin(),
        (_, HttpStatusCode.OK) => AIException.BadResponse(),
        _ => AIException.Http((int)status),
    };

    private async Task<(HttpStatusCode Status, string Body)> SendAsync(HttpRequestMessage request, TimeSpan limit,
                                                                       CancellationToken cancellationToken)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(limit);
        using var response = await client.SendAsync(request, timeout.Token);
        return (response.StatusCode, await response.Content.ReadAsStringAsync(timeout.Token));
    }

    private sealed record ClaudeResponse(
        [property: JsonPropertyName("content")] List<Block>? Content,
        [property: JsonPropertyName("stop_reason")] string? StopReason);

    private sealed record Block(
        [property: JsonPropertyName("type")] string? Type,
        [property: JsonPropertyName("text")] string? Text);

    /// <summary>SSE の1件。使うところだけ。type が error のときは、番号が直接入ることがある</summary>
    private sealed record StreamEvent(
        [property: JsonPropertyName("type")] string? Type,
        [property: JsonPropertyName("delta")] string? Delta,
        [property: JsonPropertyName("response")] StreamBody? Response,
        [property: JsonPropertyName("error")] Problem? Error,
        [property: JsonPropertyName("code")] string? Code);

    private sealed record StreamBody([property: JsonPropertyName("error")] Problem? Error);

    private sealed record Problem([property: JsonPropertyName("code")] string? Code);
}
