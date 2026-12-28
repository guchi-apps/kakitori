using System.Net;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Kakitori.Core;

/// <summary>「Sign in with ChatGPT」のログイン情報</summary>
public sealed record ChatGPTCredential
{
    /// <summary>この PC を表す番号。ログアウトしても使い続ける</summary>
    public required string HostId { get; init; }
    /// <summary>初回のログインで発行された、このアプリの登録番号</summary>
    public string? ClientId { get; init; }
    /// <summary>ログインした人（ID トークンの sub）</summary>
    public string? Subject { get; init; }
    public string? IdToken { get; init; }
    public string? AccessToken { get; init; }
    /// <summary>更新のたびに入れ替わる。もう使えないと分かったら null</summary>
    public string? RefreshToken { get; init; }
    public DateTimeOffset ExpiresAt { get; init; }
    /// <summary>更新した直後のトークンでも API が 401 を返した。ログアウトで取り消せるように、トークンは残す</summary>
    public bool IsRejected { get; init; }

    // record の既定の表示は全項目を並べるので、トークンが例外やログに出ないようにする
    public override string ToString() => nameof(ChatGPTCredential);

    internal ChatGPTCredential With(ChatGPTTokens tokens) => this with
    {
        AccessToken = tokens.AccessToken,
        RefreshToken = tokens.RefreshToken ?? RefreshToken,
        IdToken = tokens.IdToken ?? IdToken,
        ExpiresAt = DateTimeOffset.UtcNow.AddSeconds(tokens.ExpiresIn),
        IsRejected = false,
    };

    internal string? TokenValidFor(int seconds) =>
        ExpiresAt > DateTimeOffset.UtcNow.AddSeconds(seconds) ? AccessToken : null;
}

internal sealed class ChatGPTTokens
{
    [JsonPropertyName("access_token")] public required string AccessToken { get; init; }
    [JsonPropertyName("refresh_token")] public string? RefreshToken { get; init; }
    [JsonPropertyName("id_token")] public string? IdToken { get; init; }
    [JsonPropertyName("expires_in")] public required double ExpiresIn { get; init; }
    [JsonPropertyName("scope")] public string? Scope { get; init; }
}

/// <summary>トークンの受け口が返したエラーの番号</summary>
internal sealed class OAuthException(string code) : Exception(code)
{
    public string Code => Message;
}

/// <summary>
/// ChatGPT のプランの枠を使うためのトークンの保存・更新・取り消し。手順は iOS 版の ChatGPTAccount.swift と同じ
/// （https://developers.openai.com/siwc/token-sharing-open-source）。
/// トークンは暗号化したファイルとメモリだけに置き、ログにもエラーにも含めない。
/// </summary>
public sealed class ChatGPTAccount(HttpClient client, string path, Protector protector)
{
    public const string Issuer = "https://auth.openai.com";
    public const string Resource = "https://api.openai.com/v1";
    public const string PlanScope = "chatgpt.tokens.use.direct";
    /// <summary>利用枠の残りを見る・アプリごとの上限を決めるページ</summary>
    public const string UsageUrl = "https://chatgpt.com/settings/usage";
    private static readonly TimeSpan RequestLimit = TimeSpan.FromSeconds(10);

    /// <summary>もう更新に使えないことを表す番号</summary>
    private static readonly HashSet<string> UnusableCodes =
    [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ];

    /// <summary>更新するとリフレッシュトークンも入れ替わるので、更新・ログイン・ログアウトは1つずつ行う</summary>
    private readonly SemaphoreSlim gate = new(1, 1);
    private ChatGPTCredential? credential;

    internal ChatGPTCredential Credential => credential ??= Load();

    public bool IsLoggedIn => Credential is { RefreshToken: not null, IsRejected: false };

    /// <summary>ログインした記録がある。ログインが切れた後も、別のアカウントへ替えるにはログアウトが要る</summary>
    public bool IsRegistered => Credential.ClientId is not null;

    private ChatGPTCredential Load()
    {
        try
        {
            if (ProtectedFile.Read<ChatGPTCredential>(path, protector) is { } saved) return saved;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // 読めなければ、ログインしていないものとして扱う
        }
        return new() { HostId = $"urn:uuid:{Guid.NewGuid()}" };
    }

    /// <summary>期限が近ければ更新して返す。rejected（API が 401 を返したトークン）は、期限内でも使わずに更新する</summary>
    internal async Task<string> GetTokenAsync(string? rejected = null, CancellationToken cancellationToken = default)
    {
        if (!IsLoggedIn) throw AIException.NeedsLogin();
        if (Credential.TokenValidFor(300) is { } token && token != rejected) return token;
        // 途中で取り消すと、入れ替わった後のトークンを受け取れずログインが切れる。待つのをやめるだけにして、更新は続ける
        return await RefreshAsync(rejected).WaitAsync(cancellationToken);
    }

    private async Task<string> RefreshAsync(string? rejected)
    {
        await gate.WaitAsync();
        try
        {
            // 待つ間に、ほかの更新かログアウトが済んでいることがある
            var current = Credential;
            if (current.TokenValidFor(300) is { } fresh && fresh != rejected) return fresh;
            if (current is not { RefreshToken: { } used, ClientId: { } clientId }) throw AIException.NeedsLogin();
            var usable = current.TokenValidFor(30) is { } token && token != rejected ? token : null;
            try
            {
                var tokens = await RequestTokensAsync(new()
                {
                    ["grant_type"] = "refresh_token", ["client_id"] = clientId, ["refresh_token"] = used,
                });
                credential = current.With(tokens);
                TrySave();
                return tokens.AccessToken;
            }
            catch (OAuthException e) when (UnusableCodes.Contains(e.Code))
            {
                credential = current with { AccessToken = null, RefreshToken = null, ExpiresAt = default };
                TrySave();
                throw AIException.NeedsLogin();
            }
            // ほかの失敗ではログイン情報を消さない。期限の前なら今のトークンで続ける
            catch (OAuthException)
            {
                return usable ?? throw AIException.BadResponse();
            }
            catch (HttpRequestException)
            {
                return usable ?? throw AIException.Network();
            }
            catch (OperationCanceledException)
            {
                return usable ?? throw AIException.Timeout();
            }
        }
        finally
        {
            gate.Release();
        }
    }

    /// <summary>更新した後のトークンでも 401 だったときに、ログインが切れた扱いにする</summary>
    internal async Task RejectAsync(string token)
    {
        await gate.WaitAsync();
        try
        {
            if (Credential.AccessToken != token) return;
            credential = Credential with { IsRejected = true };
            TrySave();
        }
        finally
        {
            gate.Release();
        }
    }

    /// <summary>ログインした結果を保存する。保存できなければ IOException か UnauthorizedAccessException</summary>
    internal async Task LogInAsync(ChatGPTCredential next)
    {
        await gate.WaitAsync();
        try
        {
            ProtectedFile.Write(path, next, protector);
            credential = next;
        }
        finally
        {
            gate.Release();
        }
    }

    /// <summary>ログアウトする。OpenAI 側の取り消しまで確かめられたら true。確かめられなくても、この PC からは消す</summary>
    public async Task<bool> LogOutAsync()
    {
        await gate.WaitAsync();
        try
        {
            var old = Credential;
            var revoked = true;
            if (old is { RefreshToken: { } token, ClientId: { } clientId })
            {
                try
                {
                    var (status, _) = await PostAsync($"{Issuer}/api/accounts/oauth/revoke", new()
                    {
                        ["token"] = token, ["token_type_hint"] = "refresh_token", ["client_id"] = clientId,
                    });
                    revoked = status == HttpStatusCode.OK;
                }
                catch (Exception e) when (e is HttpRequestException or OperationCanceledException)
                {
                    revoked = false;
                }
            }
            // 登録番号は最初にログインした人に結び付くので、別の人でも入れるように PC の番号だけを残す
            credential = new() { HostId = old.HostId };
            // 上書きできなければ、トークンの入ったファイルごと消す
            if (!TrySave()) File.Delete(path);
            return revoked;
        }
        finally
        {
            gate.Release();
        }
    }

    /// <summary>保存できなくても、起動している間はメモリのトークンで続ける</summary>
    private bool TrySave()
    {
        try
        {
            ProtectedFile.Write(path, Credential, protector);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    internal async Task<ChatGPTTokens> RequestTokensAsync(Dictionary<string, string> fields)
    {
        var (status, body) = await PostAsync($"{Issuer}/api/accounts/oauth/token", new(fields) { ["resource"] = Resource });
        if (status != HttpStatusCode.OK) throw new OAuthException(ErrorCode(body) ?? $"http {(int)status}");
        try
        {
            return JsonSerializer.Deserialize<ChatGPTTokens>(body) ?? throw new OAuthException("bad response");
        }
        catch (JsonException)
        {
            // JsonException の文には応答の一部が入りうるので、渡さない
            throw new OAuthException("bad response");
        }
    }

    private async Task<(HttpStatusCode Status, string Body)> PostAsync(string url, Dictionary<string, string> fields)
    {
        using var timeout = new CancellationTokenSource(RequestLimit);
        using var content = new FormUrlEncodedContent(fields);
        using var response = await client.PostAsync(url, content, timeout.Token);
        return (response.StatusCode, await response.Content.ReadAsStringAsync(timeout.Token));
    }

    /// <summary>{"error":"番号"} か {"error":{"code":"番号"}} の番号。説明文は読まない</summary>
    internal static string? ErrorCode(string body)
    {
        try
        {
            var error = (JsonNode.Parse(body) as JsonObject)?["error"];
            var code = error is JsonObject detail ? detail["code"] : error;
            return code is JsonValue value && value.TryGetValue<string>(out var text) ? text : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
