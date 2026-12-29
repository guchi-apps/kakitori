using System.Buffers.Text;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Web;
using Kakitori.Core;
using Xunit;

namespace Kakitori.Tests;

/// <summary>声の指示と、ChatGPT のプランの枠</summary>
public class AITests : IDisposable
{
    private sealed record Sent(string Url, string Body, string? Token);

    /// <summary>送った内容を覚え、渡された関数の応答を返す</summary>
    private sealed class Server(Func<Sent, (HttpStatusCode, string)> answer) : HttpMessageHandler
    {
        public List<Sent> Requests { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            var sent = new Sent(request.RequestUri!.ToString(), await request.Content!.ReadAsStringAsync(token),
                                request.Headers.Authorization?.Parameter);
            Requests.Add(sent);
            var (status, body) = answer(sent);
            return new HttpResponseMessage(status) { Content = new StringContent(body, Encoding.UTF8) };
        }
    }

    private static readonly Protector Plain = new(data => data, data => data);

    private readonly string directory = Directory.CreateTempSubdirectory().FullName;

    public void Dispose() => Directory.Delete(directory, recursive: true);

    private string CredentialPath => Path.Combine(directory, "chatgpt.bin");

    private ChatGPTAccount Account(HttpMessageHandler server) => new(new HttpClient(server), CredentialPath, Plain);

    private async Task<ChatGPTAccount> LoggedIn(HttpMessageHandler server, int expiresIn = 3600)
    {
        var account = Account(server);
        await account.LogInAsync(new()
        {
            HostId = "host", ClientId = "client", Subject = "user", AccessToken = "old", RefreshToken = "refresh-1",
            ExpiresAt = DateTimeOffset.UtcNow.AddSeconds(expiresIn),
        });
        return account;
    }

    private static string Claude(string text) =>
        JsonSerializer.Serialize(new { content = new[] { new { type = "text", text } }, stop_reason = "end_turn" });

    private static string Tokens(string access, string refresh) =>
        JsonSerializer.Serialize(new { access_token = access, refresh_token = refresh, expires_in = 3600 });

    private const string Stream =
        "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"明日\"}\n\n"
        + "data: {\"type\":\"response.output_text.delta\",\"delta\":\"行きます。\"}\n\n"
        + "data: {\"type\":\"response.completed\",\"response\":{\"error\":null}}\n\n";

    private static Task<EditResult> Edit(string reply, string selection, Server? server = null) =>
        new TextPolisher(new HttpClient(server ?? new Server(_ => (HttpStatusCode.OK, Claude(reply)))))
            .EditAsync(selection, "短くして", [], new AIAccess.Claude("test-key"));

    private static Task<PolishResult> Polish(Server server, ChatGPTAccount account) =>
        new TextPolisher(new HttpClient(server)).PolishAsync("えーと明日行きます", PolishMode.Talk, [], new AIAccess.ChatGPT(account));

    [Fact]
    public async Task 指示は前後の空白を外して送り_直した文に付け直す()
    {
        var server = new Server(_ => (HttpStatusCode.OK, Claude("一\n二")));
        var result = await Edit("", "  一行目\r\n二行目\r\n", server);
        Assert.Equal(new EditResult(EditKind.Rewrite, "  一\r\n二\r\n"), result);

        using var sent = JsonDocument.Parse(server.Requests.Single().Body);
        Assert.Equal("<selection>一行目\n二行目</selection>\n<count>6</count>\n<instruction>短くして</instruction>",
                     sent.RootElement.GetProperty("messages")[0].GetProperty("content").GetString());
        Assert.Contains("<selection>", sent.RootElement.GetProperty("system").GetString());
    }

    [Theory]
    [InlineData("<answer>6文字です</answer>", EditKind.Answer, "6文字です")]
    [InlineData("<answer>6文字です</final>", EditKind.Answer, "6文字です")]
    [InlineData("<empty>", EditKind.Rewrite, "")]
    [InlineData("<unclear>", EditKind.Failed, "指示が分からなかったため、変えていません。もう一度話してください")]
    [InlineData("", EditKind.Failed, "できなかったため、変えていません")]
    [InlineData("<answer>", EditKind.Failed, "できなかったため、変えていません")]
    public async Task 指示の応答を読み分ける(string reply, EditKind kind, string text) =>
        Assert.Equal(new EditResult(kind, text), await Edit(reply, "元の文"));

    [Theory]
    [InlineData(0, 6)]
    [InlineData(600, 16)]
    [InlineData(100_000, 40)]
    public void ChatGPTは長めに待つ(int characters, int seconds) =>
        Assert.Equal(TimeSpan.FromSeconds(seconds), TextPolisher.TimeLimit(AIProvider.ChatGPT, characters));

    [Fact]
    public async Task ChatGPTの応答をつなげて返す()
    {
        var server = new Server(_ => (HttpStatusCode.OK, Stream));
        Assert.Equal(new PolishResult("明日行きます。"), await Polish(server, await LoggedIn(server)));

        var sent = server.Requests.Single();
        Assert.Equal("old", sent.Token);
        using var body = JsonDocument.Parse(sent.Body);
        Assert.False(body.RootElement.GetProperty("store").GetBoolean());
        Assert.True(body.RootElement.GetProperty("stream").GetBoolean());
    }

    [Theory]
    [InlineData(HttpStatusCode.OK, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"途中\"}\n", "整形できなかったため")]
    [InlineData(HttpStatusCode.OK,
        "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}\n",
        "ChatGPT の利用枠を使い切ったため")]
    [InlineData(HttpStatusCode.TooManyRequests, "{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}",
        "ChatGPT の利用枠を使い切ったため")]
    [InlineData(HttpStatusCode.Forbidden, "", "このアカウントでは ChatGPT のプランの枠を使えないため")]
    public async Task ChatGPTで整えられなければ理由を返す(HttpStatusCode status, string body, string notice)
    {
        var server = new Server(_ => (status, body));
        Assert.Equal(new PolishResult("えーと明日行きます", notice), await Polish(server, await LoggedIn(server)));
    }

    [Fact]
    public async Task ログインしていなければ送らない()
    {
        var server = new Server(_ => (HttpStatusCode.OK, Stream));
        Assert.Equal("ChatGPT にログインしていないため", (await Polish(server, Account(server))).Notice);
        Assert.Empty(server.Requests);
    }

    [Fact]
    public async Task 期限が近ければ更新し_入れ替わったトークンを保存する()
    {
        var server = new Server(_ => (HttpStatusCode.OK, Tokens("new", "refresh-2")));
        var account = await LoggedIn(server, expiresIn: 60);

        // 同時に求められても、更新は1回だけ
        Assert.Equal(["new", "new"], await Task.WhenAll(account.GetTokenAsync(), account.GetTokenAsync()));
        Assert.Contains("refresh_token=refresh-1", server.Requests.Single().Body);
        Assert.Equal("refresh-2", Account(server).Credential.RefreshToken);
    }

    [Fact]
    public async Task 応答が401なら更新して1回だけやり直す()
    {
        var server = new Server(sent => sent.Token switch
        {
            null => (HttpStatusCode.OK, Tokens("new", "refresh-2")),
            "new" => (HttpStatusCode.OK, Stream),
            _ => (HttpStatusCode.Unauthorized, ""),
        });
        Assert.Equal(new PolishResult("明日行きます。"), await Polish(server, await LoggedIn(server)));
    }

    [Fact]
    public async Task やり直しても401なら_ログアウトできる形でログイン切れにする()
    {
        var server = new Server(sent => sent.Token is null
            ? (HttpStatusCode.OK, Tokens("new", "refresh-2")) : (HttpStatusCode.Unauthorized, ""));
        var account = await LoggedIn(server);
        Assert.Equal("ChatGPT のログインが切れたため", (await Polish(server, account)).Notice);
        Assert.False(account.IsLoggedIn);
        Assert.True(account.IsRegistered);

        server.Requests.Clear();
        Assert.True(await account.LogOutAsync());
        Assert.Contains("token=refresh-2", server.Requests.Single().Body);
        Assert.False(account.IsRegistered);
        Assert.DoesNotContain("refresh-2", File.ReadAllText(CredentialPath));
    }

    [Theory]
    [InlineData("{\"error\":\"invalid_grant\"}", false)]
    [InlineData("{\"error\":{\"code\":\"server_error\"}}", true)]
    public async Task 更新の失敗でログイン切れにするのは_使えないと言われたときだけ(string body, bool stays)
    {
        var account = await LoggedIn(new Server(_ => (HttpStatusCode.BadRequest, body)), expiresIn: 0);
        await Assert.ThrowsAsync<AIException>(() => account.GetTokenAsync());
        Assert.Equal(stays, account.IsLoggedIn);
    }

    [Theory]
    [InlineData(true, ChatGPTAccount.PlanScope)]
    [InlineData(false, ChatGPTAccount.PlanScope)]
    [InlineData(true, "openid")]
    public async Task ログインは結果を確かめてから保存する(bool sameNonce, string scope)
    {
        var nonce = "";
        var challenge = "";
        var server = new Server(sent =>
        {
            var fields = HttpUtility.ParseQueryString(sent.Body);
            Assert.Equal("the-code", fields["code"]);
            Assert.Equal(challenge, Base64Url.EncodeToString(SHA256.HashData(Encoding.ASCII.GetBytes(fields["code_verifier"]!))));
            var claims = JsonSerializer.SerializeToUtf8Bytes(new
            {
                iss = ChatGPTAccount.Issuer, aud = new[] { "client" }, sub = "user", nonce = sameNonce ? nonce : "other",
                exp = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 60,
            });
            return (HttpStatusCode.OK, JsonSerializer.Serialize(new
            {
                access_token = "access", refresh_token = "refresh", expires_in = 3600, scope,
                id_token = $"e30.{Base64Url.EncodeToString(claims)}.sig",
            }));
        });
        var account = Account(server);
        using var browser = new HttpClient();
        var visit = Task.CompletedTask;
        var login = new ChatGPTLogin(account, url => visit = VisitAsync(url), FreePort());

        var running = login.RunAsync(CancellationToken.None);
        if (sameNonce && scope == ChatGPTAccount.PlanScope) await running;
        else await Assert.ThrowsAsync<ChatGPTLoginException>(() => running);
        await visit;
        Assert.Equal(sameNonce && scope == ChatGPTAccount.PlanScope, account.IsLoggedIn);

        async Task VisitAsync(string url)
        {
            var query = HttpUtility.ParseQueryString(new Uri(url).Query);
            (nonce, challenge) = (query["nonce"]!, query["code_challenge"]!);
            var callback = query["redirect_uri"];
            // state の合わない要求では終わらない
            Assert.Equal(HttpStatusCode.NotFound, (await browser.GetAsync($"{callback}?state=other&code=x")).StatusCode);
            var page = await browser.GetAsync($"{callback}?state={query["state"]}&code=the-code&client_id=client");
            Assert.Equal(HttpStatusCode.OK, page.StatusCode);
        }
    }

    [Fact]
    public async Task ログインは途中でやめられる()
    {
        using var cancel = new CancellationTokenSource();
        var account = Account(new Server(_ => (HttpStatusCode.OK, "")));
        var login = new ChatGPTLogin(account, _ => cancel.Cancel(), FreePort());
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => login.RunAsync(cancel.Token));
        Assert.False(account.IsLoggedIn);
    }

    [Fact]
    public async Task ブラウザを開けなくても_認可の_URL_はエラーの文に出ない()
    {
        var account = Account(new Server(_ => (HttpStatusCode.OK, "")));
        var login = new ChatGPTLogin(account, url => throw new InvalidOperationException(url), FreePort());
        var error = await Assert.ThrowsAsync<ChatGPTLoginException>(() => login.RunAsync(CancellationToken.None));
        Assert.DoesNotContain("http", error.ToString());
    }

    private static int FreePort()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }
}
