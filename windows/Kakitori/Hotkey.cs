using System.Runtime.InteropServices;

namespace Kakitori;

/// <summary>どのアプリを使っていても効くショートカットキー</summary>
internal sealed class Hotkey : NativeWindow, IDisposable
{
    private const int Id = 1;
    private const int WmHotkey = 0x0312;
    private const uint ModAlt = 0x1, ModControl = 0x2, ModNoRepeat = 0x4000;

    public event Action? Pressed;
    public bool IsRegistered { get; }

    public Hotkey(Keys key, bool control, bool alt)
    {
        CreateHandle(new CreateParams());
        var modifiers = ModNoRepeat | (control ? ModControl : 0) | (alt ? ModAlt : 0);
        IsRegistered = RegisterHotKey(Handle, Id, modifiers, (uint)key);
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WmHotkey) Pressed?.Invoke();
        base.WndProc(ref m);
    }

    public void Dispose()
    {
        if (IsRegistered) UnregisterHotKey(Handle, Id);
        DestroyHandle();
    }

    [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr window, int id);
}
