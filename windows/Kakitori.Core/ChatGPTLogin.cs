using System.Buffers.Text;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Web;

namespace Kakitori.Core;

/// <summary>ログインできなかった理由。そのまま画面に出せる文だけを持つ</summary>
public sealed class ChatGPTLoginException(string message) : Exception(message);

/// <summary>
/// 「Sign in with ChatGPT」のログイン。ブラウザで許可を取り、決まっている戻り先（127.0.0.1）で結果を受ける。
/// 確かめる内容は iOS 版の ChatGPTLogin.swift と同じ。受けた内容はログにもエラーにも含めない。
/// </summary>
public sealed class ChatGPTLogin(ChatGPTAccount account, Action<string> openBrowser, int port = ChatGPTLogin.DefaultPort)
{
    private const int DefaultPort = 53682;
    private const string CallbackPath = "/auth/callback";
    private const string Page =
        "<!doctype html><html lang=\"ja\"><meta charset=\"utf-8\"><title>kakitori</title>"
        + "<p>結果を受け取りました。このタブを閉じて、kakitori の設定の画面に戻ってください。</p></html>";

    private string RedirectUri => $"http://127.0.0.1:{port}{CallbackPath}";

    /// <summary>許可されるまで待つ。取り消したときは OperationCanceledException</summary>
    public async Task RunAsync(CancellationToken cancellationToken)
    {
        var credential = account.Credential;
        string state = Random(), nonce = Random(), verifier = Random();

        var answer = await ReceiveAsync(state, () => Open(AuthorizeUrl(credential, state, nonce, verifier)),
                                        cancellationToken);
        if (answer.TryGetValue("error", out var error))
            throw new ChatGPTLoginException(error == "access_denied"
                ? "ChatGPT の画面で許可されませんでした" : "ログインできませんでした（ChatGPT からのエラー）");
        if (!answer.TryGetValue("code", out var code)) throw Broken("code");
        answer.TryGetValue("client_id", out var issued);
        if (credential.ClientId is not null && issued is not null && issued != credential.ClientId) throw DifferentAccount();
        var clientId = credential.ClientId ?? issued ?? throw Broken("client_id");

        ChatGPTTokens tokens;
        try
        {
            tokens = await account.RequestTokensAsync(new()
            {
                ["grant_type"] = "authorization_code", ["client_id"] = clientId, ["code"] = code,
                ["code_verifier"] = verifier, ["redirect_uri"] = RedirectUri,
            });
        }
        catch (OAuthException e)
        {
            throw Broken(e.Code);
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException)
        {
            throw Broken("通信エラー");
        }
        var subject = SubjectOf(tokens.IdToken, clientId, nonce);
        if (credential.Subject is not null && credential.Subject != subject) throw DifferentAccount();
        if (tokens.Scope?.Split(' ').Contains(ChatGPTAccount.PlanScope) != true)
            throw new ChatGPTLoginException("ChatGPT のプランの利用が許可されていません。Plus か Pro のアカウントで許可してください");
        if (tokens.RefreshToken is null) throw Broken("refresh_token");
        cancellationToken.ThrowIfCancellationRequested();
        try
        {
            await account.LogInAsync((credential with { ClientId = clientId, Subject = subject }).With(tokens));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new ChatGPTLoginException("ログイン情報を保存できませんでした");
        }
    }

    private void Open(string url)
    {
        try
        {
            openBrowser(url);
        }
        catch (Exception)
        {
            // 起動に失敗した例外の文には URL（id_token_hint を含む）が入りうるので、引き継がない
            throw new ChatGPTLoginException("ブラウザを開けませんでした。既定のブラウザの設定を確かめてください");
        }
    }

    private static ChatGPTLoginException Broken(string reason) => new($"ログインできませんでした（{reason}）");

    private static ChatGPTLoginException DifferentAccount() =>
        new("前と違うアカウントです。一度ログアウトしてから、ログインしてください");

    private string AuthorizeUrl(ChatGPTCredential credential, string state, string nonce, string verifier)
    {
        var query = new Dictionary<string, string>
        {
            ["response_type"] = "code",
            ["redirect_uri"] = RedirectUri,
            ["scope"] = $"openid profile email offline_access resource.invoke {ChatGPTAccount.PlanScope}",
            ["resource"] = ChatGPTAccount.Resource,
            ["state"] = state,
            ["nonce"] = nonce,
            ["code_challenge"] = Base64Url.EncodeToString(SHA256.HashData(Encoding.ASCII.GetBytes(verifier))),
            ["code_challenge_method"] = "S256",
            ["ext_agent_host_id"] = credential.HostId,
            ["client_id"] = credential.ClientId ?? "dynamic_agent_client",
        };
        if (credential.ClientId is null) query["agent_name_hint"] = "kakitori";
        else if (credential.IdToken is not null) query["id_token_hint"] = credential.IdToken;
        return $"{ChatGPTAccount.Issuer}/api/accounts/authorize?"
               + string.Join("&", query.Select(item => $"{item.Key}={Uri.EscapeDataString(item.Value)}"));
    }

    /// <summary>この PC の中だけの待ち受け。state の合う結果が1つ届くまで待つ</summary>
    private async Task<Dictionary<string, string>> ReceiveAsync(string state, Action ready,
                                                                CancellationToken cancellationToken)
    {
        var listener = new TcpListener(IPAddress.Loopback, port);
        try
        {
            listener.Start();
        }
        catch (SocketException)
        {
            throw new ChatGPTLoginException("ログインの結果を受け取る準備ができませんでした。少し待ってやり直してください");
        }
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var received = new TaskCompletionSource<Dictionary<string, string>>(TaskCreationOptions.RunContinuationsAsynchronously);
        try
        {
            _ = AcceptAsync();
            ready();
            return await received.Task.WaitAsync(cancellationToken);
        }
        finally
        {
            stop.Cancel();
            listener.Stop();
        }

        async Task AcceptAsync()
        {
            try
            {
                // ブラウザは何も送らない接続を先に張ることがあるので、並べて受ける
                while (true) _ = AnswerAsync(await listener.AcceptTcpClientAsync(stop.Token));
            }
            catch (OperationCanceledException)
            {
                // 待ち受けの終わり
            }
            catch (Exception e) when (e is SocketException or ObjectDisposedException or InvalidOperationException)
            {
                received.TrySetException(new ChatGPTLoginException("ログインの結果を受け取れませんでした。やり直してください"));
            }
        }

        async Task AnswerAsync(TcpClient connection)
        {
            using var _ = connection;
            try
            {
                var stream = connection.GetStream();
                var answer = Parse(await ReadRequestAsync(stream, stop.Token));
                // ほかのページや古いログインからの要求では終わらせない
                var isOurs = answer is not null && answer.GetValueOrDefault("state") == state;
                var body = Encoding.UTF8.GetBytes(isOurs ? Page : "");
                var head = $"HTTP/1.1 {(isOurs ? "200 OK" : "404 Not Found")}\r\nContent-Type: text/html; charset=utf-8\r\n"
                           + $"Cache-Control: no-store\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n";
                await stream.WriteAsync((byte[])[.. Encoding.ASCII.GetBytes(head), .. body], stop.Token);
                if (isOurs) received.TrySetResult(answer!);
            }
            catch (Exception e) when (e is IOException or SocketException or OperationCanceledException)
            {
                // 途中で切れた接続は捨てる
            }
        }
    }

    /// <summary>要求の見出しの終わりまで読む</summary>
    private static async Task<string> ReadRequestAsync(NetworkStream stream, CancellationToken cancellationToken)
    {
        var buffer = new byte[65_536];
        var length = 0;
        while (length < buffer.Length)
        {
            var count = await stream.ReadAsync(buffer.AsMemory(length), cancellationToken);
            if (count == 0) break;
            length += count;
            if (buffer.AsSpan(0, length).IndexOf("\r\n\r\n"u8) >= 0) break;
        }
        return Encoding.ASCII.GetString(buffer, 0, length);
    }

    /// <summary>1行目の「GET /auth/callback?… HTTP/1.1」から、付いてきた値を取り出す。ほかの要求は null</summary>
    private static Dictionary<string, string>? Parse(string request)
    {
        var words = request.Split("\r\n")[0].Split(' ');
        if (words.Length != 3 || words[0] != "GET" || !words[1].StartsWith($"{CallbackPath}?", StringComparison.Ordinal))
            return null;
        var query = HttpUtility.ParseQueryString(words[1][(CallbackPath.Length + 1)..]);
        return query.AllKeys.OfType<string>().ToDictionary(key => key, key => query[key] ?? "");
    }

    /// <summary>
    /// ID トークンの中身を確かめて sub を返す。
    /// トークンの受け口から TLS で直接受け取ったものだけを読むので、署名は確かめない（OpenID Connect Core 3.1.3.7）
    /// </summary>
    private static string SubjectOf(string? idToken, string clientId, string nonce)
    {
        try
        {
            var parts = idToken?.Split('.') ?? [];
            if (parts.Length != 3) throw Broken("id_token");
            using var document = JsonDocument.Parse(Base64Url.DecodeFromChars(parts[1]));
            var claims = document.RootElement;
            var audience = claims.GetProperty("aud");
            var isForUs = audience.ValueKind == JsonValueKind.Array
                ? audience.EnumerateArray().Any(item => item.GetString() == clientId)
                : audience.GetString() == clientId;
            if (!isForUs || claims.GetProperty("iss").GetString() != ChatGPTAccount.Issuer
                || claims.GetProperty("nonce").GetString() != nonce
                || claims.GetProperty("exp").GetDouble() < DateTimeOffset.UtcNow.ToUnixTimeSeconds() - 60)
                throw Broken("id_token");
            return claims.GetProperty("sub").GetString() ?? throw Broken("id_token");
        }
        catch (Exception e) when (e is JsonException or FormatException or KeyNotFoundException or InvalidOperationException)
        {
            throw Broken("id_token");
        }
    }

    private static string Random() => Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));
}
