namespace Kakitori.Core;

/// <summary>ショートカットキーの組み合わせ。Key は Windows の仮想キーコード。RightAlt は右側の Alt だけで反応する</summary>
public sealed record HotkeyChoice(int Key, bool Control, bool Alt, bool Shift, bool RightAlt = false)
{
    /// <summary>録音のキーの標準</summary>
    public static readonly HotkeyChoice Default = new(0x20, Control: true, Alt: true, Shift: false);

    /// <summary>選んだ文への声の指示に使うキーの標準</summary>
    public static readonly HotkeyChoice EditDefault = new(0x20, Control: false, Alt: true, Shift: false, RightAlt: true);

    /// <summary>録音のキーが指示の標準と重なるときに使う。以前の版の指示のキー</summary>
    public static readonly HotkeyChoice EditFallback = new(0x20, Control: true, Alt: true, Shift: true);

    /// <summary>同じ押し方で両方が反応しうる。「Alt」は左右どちらでも反応するので、右Alt の同じ組み合わせと重なる</summary>
    public bool Overlaps(HotkeyChoice other) =>
        Key == other.Key && Control == other.Control && Alt == other.Alt && Shift == other.Shift;

    /// <summary>指示に使うキー。保存が無ければ標準にし、録音のキーと重なるなら別のキーにする</summary>
    public static HotkeyChoice ForEdit(HotkeyChoice record, HotkeyChoice? saved)
    {
        var edit = saved ?? EditDefault;
        if (!edit.Overlaps(record)) return edit;
        return EditFallback.Overlaps(record) ? EditDefault : EditFallback;
    }

    public string Title =>
        (Control ? "Ctrl+" : "") + (RightAlt ? "右Alt+" : Alt ? "Alt+" : "") + (Shift ? "Shift+" : "")
        + (KeyName(Key) ?? "?");

    /// <summary>
    /// 選べない理由（画面に出す文）。選べるなら null。
    /// ふだんの入力を奪わないように、Ctrl か Alt を含むものに限る。
    /// Ctrl との定番の組み合わせ（全選択・コピー・貼り付け・切り取り・取り消し）は選べない。Ctrl+V は文の貼り付けにも使う。
    /// </summary>
    public string? Problem =>
        !Control && !Alt ? "Ctrl か Alt を押しながら、ほかのキーを押してください"
        : KeyName(Key) is null ? "このキーは使えません（記号のキーなどは選べません）"
        : Control && !Alt && !Shift && Key is 'A' or 'C' or 'V' or 'X' or 'Z'
            ? "Ctrl+A・C・V・X・Z は使えません（全選択やコピーなどの操作に使います）"
        : null;

    public bool IsValid => Problem is null && (Alt || !RightAlt);

    public override string ToString() =>
        $"{(Control ? 1 : 0) | (Alt ? 2 : 0) | (Shift ? 4 : 0) | (RightAlt ? 8 : 0)}:{Key}";

    /// <summary>ToString の形から戻す。読めないものや使えない組み合わせは null</summary>
    public static HotkeyChoice? Parse(string text)
    {
        var parts = text.Trim().Split(':');
        if (parts.Length != 2 || !int.TryParse(parts[0], out var modifiers) || !int.TryParse(parts[1], out var key))
            return null;
        var choice = new HotkeyChoice(key, (modifiers & 1) != 0, (modifiers & 2) != 0, (modifiers & 4) != 0,
            (modifiers & 8) != 0);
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
