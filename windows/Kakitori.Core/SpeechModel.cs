namespace Kakitori.Core;

/// <summary>認識モデルの取得。版と SHA-256 を固定し、合わないファイルは使わない</summary>
public sealed record SpeechModel(string FileName, Uri Url, long Size, string Sha256)
{
    public static readonly SpeechModel Default = new(
        "ggml-large-v3-turbo-q5_0.bin",
        new Uri("https://huggingface.co/ggerganov/whisper.cpp/resolve/"
                + "5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin"),
        574_041_195,
        "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2");

    /// <summary>取得済みならそのパスを返し、無ければ取得する。progress は百分率</summary>
    public async Task<string> EnsureAsync(HttpClient client, string directory, IProgress<int>? progress = null,
                                          CancellationToken cancellationToken = default)
    {
        var path = Path.Combine(directory, FileName);
        // 照合できたファイルだけをこの名前にするので、あれば使える
        if (File.Exists(path)) return path;
        await VerifiedDownload.SaveAsync(client, Url, Size, Sha256, path, "認識モデルのファイルが壊れています", progress, cancellationToken);
        return path;
    }
}
