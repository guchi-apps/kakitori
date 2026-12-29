using System.Security.Cryptography;

namespace Kakitori.Core;

/// <summary>SHA-256 を照合しながらの取得。合わないファイルは残さない</summary>
internal static class VerifiedDownload
{
    /// <param name="progress">百分率</param>
    public static async Task SaveAsync(HttpClient client, Uri url, long size, string sha256, string path, string broken,
                                       IProgress<int>? progress, CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var partial = path + ".part";
        try
        {
            using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
            response.EnsureSuccessStatusCode();
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var source = await response.Content.ReadAsStreamAsync(cancellationToken))
            await using (var file = File.Create(partial))
            {
                var buffer = new byte[1 << 16];
                long received = 0;
                var reported = -1;
                int read;
                while ((read = await source.ReadAsync(buffer, cancellationToken)) > 0)
                {
                    hash.AppendData(buffer, 0, read);
                    await file.WriteAsync(buffer.AsMemory(0, read), cancellationToken);
                    received += read;
                    var percent = (int)Math.Min(100, received * 100 / size);
                    if (percent != reported) progress?.Report(reported = percent);
                }
            }
            if (!Convert.ToHexString(hash.GetHashAndReset()).Equals(sha256, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException(broken);
            File.Move(partial, path, overwrite: true);
        }
        finally
        {
            File.Delete(partial);
        }
    }
}
