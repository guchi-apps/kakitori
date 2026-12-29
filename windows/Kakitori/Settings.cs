using System.Security.Cryptography;
using System.Text;
using Kakitori.Core;

namespace Kakitori;

/// <summary>
/// 設定・履歴・単語帳の保存先。API キー・ChatGPT のトークン・履歴・単語帳は DPAPI で Windows のユーザーに結び付けて暗号化し、平文ではどこにも書かない。
/// </summary>
internal static class Settings
{
    private static readonly string Roaming =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "kakitori");

    // GPU の可否と時間は PC ごとに違うので、ほかの PC へ同期されない場所に置く
    private static readonly string Local =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "kakitori");

    public static readonly string ModelDirectory = Path.Combine(Local, "models");
    public static readonly string UpdateDirectory = Path.Combine(Local, "updates");
    public static readonly UpdateRecord Updates = new(UpdateDirectory);
    public static readonly GpuGuard Gpu = new(Local);
    public static readonly TimingLog Timings = new(Path.Combine(Local, "timings.txt"));

    private static readonly Protector Dpapi = new(
        data => ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser),
        data => ProtectedData.Unprotect(data, null, DataProtectionScope.CurrentUser));

    // 話した内容は、ほかの PC へ同期されない場所に置く
    public static readonly History History = new(Path.Combine(Local, "history"), Dpapi);
    public static readonly WordDictionary Words = new(Path.Combine(Roaming, "words.bin"), Dpapi);

    /// <summary>トークンは更新のたびに入れ替わり、ほかの PC と共有できないので、同期されない場所に置く</summary>
    public static readonly ChatGPTAccount ChatGPT =
        new(new HttpClient { Timeout = Timeout.InfiniteTimeSpan }, Path.Combine(Local, "chatgpt.bin"), Dpapi);

    private static string ProviderPath => Path.Combine(Local, "provider.txt");

    /// <summary>整形と声の指示に使う AI。ログインは PC ごとなので、同期されない場所に置く</summary>
    public static AIProvider Provider
    {
        get => File.Exists(ProviderPath) && Enum.TryParse<AIProvider>(File.ReadAllText(ProviderPath), out var provider)
            ? provider : AIProvider.Claude;
        set
        {
            Directory.CreateDirectory(Local);
            File.WriteAllText(ProviderPath, value.ToString());
        }
    }

    public static AIAccess Access =>
        Provider == AIProvider.ChatGPT ? new AIAccess.ChatGPT(ChatGPT) : new AIAccess.Claude(ApiKey);

    private static string KeyPath => Path.Combine(Roaming, "claude-api-key.bin");
    private static string ModePath => Path.Combine(Roaming, "mode.txt");

    private static string HotkeyPath => Path.Combine(Roaming, "hotkey.txt");

    public static HotkeyChoice Hotkey
    {
        get => (File.Exists(HotkeyPath) ? HotkeyChoice.Parse(File.ReadAllText(HotkeyPath)) : null)
               ?? HotkeyChoice.Default;
        set
        {
            Directory.CreateDirectory(Roaming);
            File.WriteAllText(HotkeyPath, value.ToString());
        }
    }

    private static string EditHotkeyPath => Path.Combine(Roaming, "edit-hotkey.txt");

    /// <summary>選んだ文への指示のキー。録音のキーと重ならないものを返すので、Hotkey より後に読む</summary>
    public static HotkeyChoice EditHotkey
    {
        get => HotkeyChoice.ForEdit(Hotkey,
            File.Exists(EditHotkeyPath) ? HotkeyChoice.Parse(File.ReadAllText(EditHotkeyPath)) : null);
        set
        {
            Directory.CreateDirectory(Roaming);
            File.WriteAllText(EditHotkeyPath, value.ToString());
        }
    }

    public static string? ApiKey
    {
        get
        {
            if (!File.Exists(KeyPath)) return null;
            try
            {
                return Encoding.UTF8.GetString(Dpapi.Unprotect(File.ReadAllBytes(KeyPath)));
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
            File.WriteAllBytes(KeyPath, Dpapi.Protect(Encoding.UTF8.GetBytes(value.Trim())));
        }
    }

    /// <summary>話しながら文字を表示するか。PC の速さで決めるので、同期されない場所に置く</summary>
    public static bool LivePreview
    {
        get => !IsMarked("no-live-preview");
        set => Mark("no-live-preview", !value);
    }

    /// <summary>新しい版を自動で入れるか</summary>
    public static bool AutoUpdate
    {
        get => !IsMarked("no-auto-update");
        set => Mark("no-auto-update", !value);
    }

    private static bool IsMarked(string name) => File.Exists(Path.Combine(Local, name));

    private static void Mark(string name, bool on)
    {
        Directory.CreateDirectory(Local);
        var path = Path.Combine(Local, name);
        if (on) File.WriteAllText(path, "");
        else File.Delete(path);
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
