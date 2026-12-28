using System.Runtime.InteropServices;

namespace Kakitori;

/// <summary>クリップボードと Ctrl+V で、使っているアプリのカーソル位置へ入れる</summary>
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
        // ショートカットの Ctrl・Alt が押されたままだと、別の操作になる
        for (var i = 0; i < 100 && ModifierIsDown(); i++) await Task.Delay(20);
        if (GetForegroundWindow() != target)
        {
            Copy(text);
            return false;
        }

        var previous = Clipboard.ContainsText() ? Clipboard.GetText() : null;
        Copy(text, temporary: true);
        var sequence = GetClipboardSequenceNumber();
        SendCtrlV();
        // 貼り付け先が読み終える前に戻すと、元の文字が貼られる
        await Task.Delay(500);
        // 待つ間にほかのアプリがコピーしていたら、上書きしない
        if (GetClipboardSequenceNumber() == sequence)
        {
            // 元の文字が除外指定付きだったかもしれないので、戻すときも履歴と同期に残さない
            if (previous is { Length: > 0 }) Copy(previous, temporary: true);
            else Clipboard.Clear();
        }
        return true;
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

    private static void SendCtrlV()
    {
        const ushort control = (ushort)Keys.ControlKey;
        const ushort v = (ushort)Keys.V;
        Input[] inputs = [Key(control, false), Key(v, false), Key(v, true), Key(control, true)];
        if (SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>()) != inputs.Length)
            throw new InvalidOperationException("貼り付けのキー操作を送れませんでした。「直前の文をコピー」で取り出せます");
    }

    private static Input Key(ushort key, bool up) => new()
    {
        Type = 1, // INPUT_KEYBOARD
        Data = new InputUnion { Keyboard = new KeyboardInput { Key = key, Flags = up ? 2u : 0u } },
    };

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
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
}
