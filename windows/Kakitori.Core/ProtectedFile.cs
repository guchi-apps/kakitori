using System.Security.Cryptography;
using System.Text.Json;

namespace Kakitori.Core;

/// <summary>保存する内容の暗号化と復号。Windows の DPAPI は画面側にあるので、外から渡す</summary>
public sealed record Protector(Func<byte[], byte[]> Protect, Func<byte[], byte[]> Unprotect);

/// <summary>話した内容や単語を、暗号化した JSON のファイルで読み書きする</summary>
internal static class ProtectedFile
{
    /// <summary>書いている途中で止まっても、前の内容が壊れないように置き換える</summary>
    public static void Write<T>(string path, T value, Protector protector)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temporary = path + ".tmp";
        File.WriteAllBytes(temporary, protector.Protect(JsonSerializer.SerializeToUtf8Bytes(value)));
        File.Move(temporary, path, overwrite: true);
    }

    /// <summary>別のユーザーや PC から持ってきたファイルや壊れたファイルは読めないので、無いものとして扱う</summary>
    public static T? Read<T>(string path, Protector protector) where T : class
    {
        if (!File.Exists(path)) return null;
        try
        {
            return JsonSerializer.Deserialize<T>(protector.Unprotect(File.ReadAllBytes(path)));
        }
        catch (Exception e) when (e is CryptographicException or JsonException)
        {
            return null;
        }
    }
}
