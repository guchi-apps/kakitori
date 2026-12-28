using System.Security.Cryptography;
using System.Text;
using Kakitori.Core;

namespace Kakitori;

/// <summary>
/// 設定の保存先。API キーは DPAPI で Windows のユーザーに結び付けて暗号化し、平文ではどこにも書かない。
/// </summary>
internal static class Settings
{
    private static readonly string Roaming =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "kakitori");

    public static readonly string ModelDirectory =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "kakitori", "models");

    private static string KeyPath => Path.Combine(Roaming, "claude-api-key.bin");
    private static string ModePath => Path.Combine(Roaming, "mode.txt");

    public static string? ApiKey
    {
        get
        {
            if (!File.Exists(KeyPath)) return null;
            try
            {
                var data = ProtectedData.Unprotect(File.ReadAllBytes(KeyPath), null, DataProtectionScope.CurrentUser);
                return Encoding.UTF8.GetString(data);
            }
            catch (CryptographicException)
            {
                // 別のユーザーや PC から持ってきたファイルは読めないので、未設定にする
                return null;
            }
        }
        set
        {
            if (string.IsNullOrWhiteSpace(value))
            {
                File.Delete(KeyPath);
                return;
            }
            Directory.CreateDirectory(Roaming);
            var data = Encoding.UTF8.GetBytes(value.Trim());
            File.WriteAllBytes(KeyPath, ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser));
        }
    }

    public static PolishMode Mode
    {
        get => File.Exists(ModePath) && Enum.TryParse<PolishMode>(File.ReadAllText(ModePath), out var mode)
            ? mode : PolishMode.Talk;
        set
        {
            Directory.CreateDirectory(Roaming);
            File.WriteAllText(ModePath, value.ToString());
        }
    }
}
