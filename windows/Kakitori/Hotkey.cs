using System.Runtime.InteropServices;
using Kakitori.Core;

namespace Kakitori;

/// <summary>どのアプリを使っていても効くショートカットキー。起動し直さずに登録し直せる</summary>
internal sealed class Hotkey : NativeWindow, IDisposable
{
    private const int Id = 1;
    private const int WmHotkey = 0x0312;
    private const uint ModAlt = 0x1, ModControl = 0x2, ModShift = 0x4, ModNoRepeat = 0x4000;

    public event Action? Pressed;
    public bool IsRegistered { get; private set; }

    public Hotkey() => CreateHandle(new CreateParams());

    /// <summary>今の登録を外して、登録し直す。ほかのアプリが使っていると false</summary>
    public bool Register(HotkeyChoice choice)
    {
        Unregister();
        var modifiers = ModNoRepeat | (choice.Control ? ModControl : 0) | (choice.Alt ? ModAlt : 0)
                        | (choice.Shift ? ModShift : 0);
        return IsRegistered = RegisterHotKey(Handle, Id, modifiers, (uint)choice.Key);
    }

    public void Unregister()
    {
        if (IsRegistered) UnregisterHotKey(Handle, Id);
        IsRegistered = false;
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WmHotkey) Pressed?.Invoke();
        base.WndProc(ref m);
    }

    public void Dispose()
    {
        Unregister();
        DestroyHandle();
    }

    [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr window, int id);
}
