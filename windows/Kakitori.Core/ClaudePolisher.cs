using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Kakitori.Core;

/// <summary>入力する文。整えられなかったときは認識結果のままで、Notice に理由が入る</summary>
public sealed record PolishResult(string Text, string? Notice = null);

/// <summary>
/// 認識結果を Claude API で整える。リクエストの形と打ち切り時間は iOS 版の TextPolisher.swift と同じ。
/// 認識結果・整形結果・単語・API キーは、ログにもエラーにも含めない。
/// </summary>
public sealed class ClaudePolisher(HttpClient client)
{
    public const string Model = "claude-sonnet-5-6";
    private const int MaxTokens = 4096;
    /// <summary>プロンプトの決まりで、入力する内容が無いことを表す出力</summary>
    private const string EmptyOutput = "<empty>";

    public static TimeSpan TimeLimit(int characters) =>
        TimeSpan.FromSeconds(Math.Clamp(3 + (characters - 200) / 100.0, 3, 15));

    public async Task<PolishResult> PolishAsync(string transcript, PolishMode mode, IReadOnlyList<DictionaryWord> words,
                                                string? apiKey,
                                                CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrEmpty(apiKey)) return new(transcript, "APIキーが未設定のため");
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeLimit(transcript.Length));
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, "https://api.anthropic.com/v1/messages");
            request.Headers.Add("x-api-key", apiKey);
            request.Headers.Add("anthropic-version", "2023-06-01");
            request.Content = JsonContent.Create(new
            {
                model = Model,
                max_tokens = MaxTokens,
                output_config = new { effort = "low" },
                system = mode.Prompt() + WordDictionary.PromptSection(words),
                messages = new[] { new { role = "user", content = $"<transcript>{transcript}</transcript>" } },
            });
            using var response = await client.SendAsync(request, timeout.Token);
            if (response.StatusCode == HttpStatusCode.Unauthorized) return new(transcript, "APIキーが正しくないため");
            if (response.StatusCode != HttpStatusCode.OK)
                return new(transcript, $"APIエラー（{(int)response.StatusCode}）のため");

            var body = await response.Content.ReadFromJsonAsync<Response>(timeout.Token);
            // 途中で切れた応答は使わない
            if (body?.StopReason != "end_turn" || body.Content is null) return new(transcript, "整形できなかったため");
            var text = string.Concat(body.Content.Where(b => b.Type == "text").Select(b => b.Text)).Trim();
            return new(text == EmptyOutput ? "" : text);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return new(transcript, "整形が時間切れのため");
        }
        catch (HttpRequestException)
        {
            return new(transcript, "通信できないため");
        }
        catch (Exception e) when (e is JsonException or FormatException)
        {
            // FormatException はキーに改行など、ヘッダーに使えない文字があるとき
            return new(transcript, "整形できなかったため");
        }
    }

    private sealed record Response(
        [property: JsonPropertyName("content")] List<Block>? Content,
        [property: JsonPropertyName("stop_reason")] string? StopReason);

    private sealed record Block(
        [property: JsonPropertyName("type")] string? Type,
        [property: JsonPropertyName("text")] string? Text);
}
