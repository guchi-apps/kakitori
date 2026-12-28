namespace Kakitori.Core;

/// <summary>ショートカットキーの組み合わせ。Key は Windows の仮想キーコード</summary>
public sealed record HotkeyChoice(int Key, bool Control, bool Alt, bool Shift)
{
    public static readonly HotkeyChoice Default = new(0x20, Control: true, Alt: true, Shift: false);

    /// <summary>選んだ文への声の指示に使う組み合わせ。変えられないので、録音のキーには選べない</summary>
    public static readonly HotkeyChoice Edit = new(0x20, Control: true, Alt: true, Shift: true);

    /// <summary>以前の版で録音のキーに選べた指示のキーが、保存されたまま残っている</summary>
    public static bool IsTaken(string saved) => saved.Trim() == Edit.ToString();

    public string Title =>
        (Control ? "Ctrl+" : "") + (Alt ? "Alt+" : "") + (Shift ? "Shift+" : "") + (KeyName(Key) ?? "?");

    /// <summary>
    /// ふだんの入力を奪わないように、Ctrl か Alt を含むものに限る。
    /// Ctrl との定番の組み合わせ（全選択・コピー・貼り付け・切り取り・取り消し）は選べない。Ctrl+V は文の貼り付けにも使う。
    /// </summary>
    public bool IsValid =>
        this != Edit && (Control || Alt) && KeyName(Key) is not null && !(Control && !Alt && !Shift && (Key is 'A' or 'C' or 'V' or 'X' or 'Z'));

    public override string ToString() => $"{(Control ? 1 : 0) | (Alt ? 2 : 0) | (Shift ? 4 : 0)}:{Key}";

    /// <summary>ToString の形から戻す。読めないものや使えない組み合わせは null</summary>
    public static HotkeyChoice? Parse(string text)
    {
        var parts = text.Trim().Split(':');
        if (parts.Length != 2 || !int.TryParse(parts[0], out var modifiers) || !int.TryParse(parts[1], out var key))
            return null;
        var choice = new HotkeyChoice(key, (modifiers & 1) != 0, (modifiers & 2) != 0, (modifiers & 4) != 0);
        return choice.IsValid ? choice : null;
    }

    /// <summary>選べるキーの表示名。キーボードの配列で変わる記号のキーは選べない</summary>
    private static string? KeyName(int key) => key switch
    {
        >= '0' and <= '9' or >= 'A' and <= 'Z' => ((char)key).ToString(),
        >= 0x60 and <= 0x69 => $"テンキー{key - 0x60}",
        >= 0x70 and <= 0x87 => $"F{key - 0x6F}",
        0x09 => "Tab",
        0x0D => "Enter",
        0x13 => "Pause",
        0x1C => "変換",
        0x1D => "無変換",
        0x20 => "Space",
        0x21 => "PageUp",
        0x22 => "PageDown",
        0x23 => "End",
        0x24 => "Home",
        0x25 => "←",
        0x26 => "↑",
        0x27 => "→",
        0x28 => "↓",
        0x2D => "Insert",
        _ => null,
    };
}
