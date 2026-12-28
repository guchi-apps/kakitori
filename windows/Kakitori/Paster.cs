using System.Runtime.InteropServices;
using Kakitori.Core;

namespace Kakitori;

/// <summary>クリップボードとキー操作で、使っているアプリのカーソル位置へ文を入れる・選んだ文を読む</summary>
internal static class Paster
{
    public static IntPtr ForegroundWindow => GetForegroundWindow();

    public static bool IsOwnWindow(IntPtr window)
    {
        GetWindowThreadProcessId(window, out var process);
        return process == Environment.ProcessId;
    }

    /// <summary>
    /// 貼り付け先が target から変わっていたら、貼らずにクリップボードへ残して false を返す。
    /// 貼った後は、元の文字を戻す（文字以外は戻せない）。管理者権限の画面には届かない。
    /// </summary>
    public static async Task<bool> PasteAsync(string text, IntPtr target)
    {
        await WaitForModifiersAsync();
        if (GetForegroundWindow() != target)
        {
            Copy(text);
            return false;
        }

        var previous = ReadClipboard();
        Copy(text, temporary: true);
        var sequence = GetClipboardSequenceNumber();
        if (!Send((ushort)Keys.V, control: true))
            throw new InvalidOperationException("貼り付けのキー操作を送れませんでした。「直前の文をコピー」で取り出せます");
        // 貼り付け先が読み終える前に戻すと、元の文字が貼られる
        await Task.Delay(500);
        // 待つ間にほかのアプリがコピーしていたら、上書きしない
        if (GetClipboardSequenceNumber() == sequence) Restore(previous);
        return true;
    }

    /// <summary>
    /// target で選ばれている文を、コピーのキー操作で読む。選ばれていない・コピーできないときは null。
    /// 選んでいないのに行をコピーするエディタは、目印が付いていれば選ばれていない扱いにする。
    /// Ctrl+C は、ターミナルで動いている処理を止めるので使わない。クリップボードの文字は元へ戻す（文字以外は戻せない）。
    /// </summary>
    public static async Task<string?> ReadSelectionAsync(IntPtr target)
    {
        await WaitForModifiersAsync();
        if (GetForegroundWindow() != target || ModifierIsDown()) return null;

        var previous = ReadClipboard();
        var before = GetClipboardSequenceNumber();
        if (!Send((ushort)Keys.Insert, control: true)) return null;
        for (var i = 0; i < 50 && GetClipboardSequenceNumber() == before; i++) await Task.Delay(20);
        if (GetClipboardSequenceNumber() == before) return null;
        // 形式ごとに分けて書き込むアプリがあるので、書き終わるのを待つ
        await Task.Delay(100);
        var text = IsLineCopy() ? null : ReadClipboard();
        Restore(previous);
        return text;
    }

    /// <summary>
    /// target に戻り、選ばれている文が original のままなら text に置き換える。
    /// 選択が変わっていたら、置き換えずにクリップボードへ残して false を返す。
    /// </summary>
    public static async Task<bool> ReplaceSelectionAsync(string text, string original, IntPtr target)
    {
        SetForegroundWindow(target);
        for (var i = 0; i < 25 && GetForegroundWindow() != target; i++) await Task.Delay(20);
        if (await ReadSelectionAsync(target) != original)
        {
            if (text.Length > 0) Copy(text);
            return false;
        }
        // 空の文は貼り付けられない
        if (text.Length == 0) return Send((ushort)Keys.Delete);
        return await PasteAsync(text, target);
    }

    private static bool IsLineCopy()
    {
        if (Clipboard.GetDataObject() is not { } data) return false;
        var formats = data.GetFormats(false);
        var chromium = formats.Contains(LineCopy.ChromiumCustomData)
            ? (data.GetData(LineCopy.ChromiumCustomData, false) as MemoryStream)?.ToArray() : null;
        return LineCopy.IsWholeLine(formats, chromium);
    }

    private static string? ReadClipboard() => Clipboard.ContainsText() ? Clipboard.GetText() : null;

    /// <summary>元の文字が除外指定付きだったかもしれないので、戻すときも履歴と同期に残さない</summary>
    private static void Restore(string? previous)
    {
        if (previous is { Length: > 0 }) Copy(previous, temporary: true);
        else Clipboard.Clear();
    }

    /// <summary>ショートカットの Ctrl・Alt が押されたままだと、別の操作になる</summary>
    private static async Task WaitForModifiersAsync()
    {
        for (var i = 0; i < 100 && ModifierIsDown(); i++) await Task.Delay(20);
    }

    /// <param name="temporary">貼り付けのために一時的に置くときと元の文字を戻すときは、クリップボードの履歴と同期に残さない</param>
    public static void Copy(string text, bool temporary = false)
    {
        var data = new DataObject();
        data.SetData(DataFormats.UnicodeText, text);
        if (temporary)
        {
            data.SetData("ExcludeClipboardContentFromMonitorProcessing", new MemoryStream(new byte[4]));
            data.SetData("CanIncludeInClipboardHistory", new MemoryStream(new byte[4]));
            data.SetData("CanUploadToCloudClipboard", new MemoryStream(new byte[4]));
        }
        Clipboard.SetDataObject(data, true, 10, 50);
    }

    private static bool ModifierIsDown() =>
        new[] { Keys.ControlKey, Keys.Menu, Keys.ShiftKey, Keys.LWin, Keys.RWin }
            .Any(key => (GetAsyncKeyState((int)key) & 0x8000) != 0);

    private static bool Send(ushort key, bool control = false)
    {
        const ushort controlKey = (ushort)Keys.ControlKey;
        Input[] inputs = control
            ? [Key(controlKey, false), Key(key, false), Key(key, true), Key(controlKey, true)]
            : [Key(key, false), Key(key, true)];
        return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>()) == inputs.Length;
    }

    private static Input Key(ushort key, bool up) => new()
    {
        Type = 1, // INPUT_KEYBOARD
        Data = new InputUnion { Keyboard = new KeyboardInput { Key = key, Flags = (up ? 2u : 0u) | (IsExtended(key) ? 1u : 0u) } },
    };

    /// <summary>印を付けないと、テンキーの Insert・Delete と見分けられない</summary>
    private static bool IsExtended(ushort key) => key is (ushort)Keys.Insert or (ushort)Keys.Delete;

    [StructLayout(LayoutKind.Sequential)]
    private struct Input
    {
        public uint Type;
        public InputUnion Data;
    }

    // 共用体の大きさは一番大きい MouseInput に合わせる必要がある
    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion
    {
        [FieldOffset(0)] public MouseInput Mouse;
        [FieldOffset(0)] public KeyboardInput Keyboard;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MouseInput
    {
        public int X, Y;
        public uint MouseData, Flags, Time;
        public IntPtr ExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyboardInput
    {
        public ushort Key, Scan;
        public uint Flags, Time;
        public IntPtr ExtraInfo;
    }

    [DllImport("user32.dll")] private static extern uint SendInput(uint count, Input[] inputs, int size);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
}
