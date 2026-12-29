using System.Net;
using System.Security.Cryptography;
using System.Text.Json;

namespace Kakitori.Core;

/// <summary>
/// GitHub Releases にある、今より新しい版のインストーラー。
/// 署名していないので、出どころは HTTPS と配布元の URL で、中身は Release に載っている SHA-256 で確かめる。
/// </summary>
public sealed record AppUpdate(Version Version, Uri Url, long Size, string Sha256)
{
    public const string AssetName = "kakitori-setup.exe";
    private const string Latest = "https://api.github.com/repos/guchi-apps/kakitori/releases/latest";
    private const string DownloadPrefix = "https://github.com/guchi-apps/kakitori/releases/download/";

    /// <summary>新しい版が無ければ null。Release ができてからインストーラーが付くまでの間も null</summary>
    public static async Task<AppUpdate?> FindAsync(HttpClient client, Version current, CancellationToken cancellationToken = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, Latest);
        // GitHub の API は User-Agent が無いと断る
        request.Headers.UserAgent.ParseAdd("kakitori");
        request.Headers.Accept.ParseAdd("application/vnd.github+json");
        using var response = await client.SendAsync(request, cancellationToken);
        if (response.StatusCode == HttpStatusCode.NotFound) return null;
        response.EnsureSuccessStatusCode();
        using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync(cancellationToken));
        var release = json.RootElement;
        if (!Version.TryParse(release.GetProperty("tag_name").GetString()?.TrimStart('v'), out var version) || version <= current)
            return null;
        foreach (var asset in release.GetProperty("assets").EnumerateArray())
        {
            if (asset.GetProperty("name").GetString() != AssetName) continue;
            var url = asset.GetProperty("browser_download_url").GetString() ?? "";
            var digest = asset.TryGetProperty("digest", out var value) ? value.GetString() ?? "" : "";
            var size = asset.GetProperty("size").GetInt64();
            // 照合できないものは入れない
            if (!url.StartsWith(DownloadPrefix, StringComparison.Ordinal) || !digest.StartsWith("sha256:", StringComparison.Ordinal) || size <= 0)
                return null;
            return new AppUpdate(version, new Uri(url), size, digest["sha256:".Length..]);
        }
        return null;
    }

    /// <summary>インストーラーのパスを返す。取得済みなら照合し直して使い、前の版のものは消す</summary>
    public async Task<string> DownloadAsync(HttpClient client, string directory, CancellationToken cancellationToken = default)
    {
        Directory.CreateDirectory(directory);
        var path = Path.Combine(directory, $"kakitori-setup-{Version}.exe");
        foreach (var old in Directory.GetFiles(directory, "kakitori-setup-*").Where(file => file != path))
        {
            try
            {
                File.Delete(old);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // まだ動いているインストーラーは、次の機会に消す
            }
        }
        if (File.Exists(path))
        {
            await using var file = File.OpenRead(path);
            if (Convert.ToHexString(await SHA256.HashDataAsync(file, cancellationToken)).Equals(Sha256, StringComparison.OrdinalIgnoreCase))
                return path;
        }
        await VerifiedDownload.SaveAsync(client, Url, Size, Sha256, path, "更新のファイルが壊れています", null, cancellationToken);
        return path;
    }
}

public enum UpdateOutcome { None, Updated, Failed }

/// <summary>入れ替えの結果を、起動し直した後に確かめる。失敗した版は、自動では入れ直さない（失敗と再起動を繰り返すため）</summary>
public sealed class UpdateRecord(string directory)
{
    private string PendingPath => Path.Combine(directory, "pending.txt");
    private string FailedPath => Path.Combine(directory, "failed.txt");

    public void Begin(Version version)
    {
        Directory.CreateDirectory(directory);
        File.WriteAllText(PendingPath, version.ToString());
    }

    /// <summary>直前の入れ替えの結果。1回だけ返す。ファイルを使えないときも起動は続けられるように、例外にせず None を返す（次の起動で確かめ直す）</summary>
    public UpdateOutcome Finish(Version current)
    {
        try
        {
            if (Read(PendingPath) is not { } target) return UpdateOutcome.None;
            var updated = current >= target;
            if (updated) File.Delete(FailedPath);
            else File.WriteAllText(FailedPath, target.ToString());
            File.Delete(PendingPath);
            return updated ? UpdateOutcome.Updated : UpdateOutcome.Failed;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return UpdateOutcome.None;
        }
    }

    /// <summary>自動では入れ直さない版か。結果を確かめられていない版と、記録を読めないときも含める</summary>
    public bool HasFailed(Version version)
    {
        try
        {
            return Read(FailedPath) == version || Read(PendingPath) == version;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return true;
        }
    }

    private static Version? Read(string path) =>
        File.Exists(path) && Version.TryParse(File.ReadAllText(path), out var version) ? version : null;
}
