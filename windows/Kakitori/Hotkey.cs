using System.Runtime.InteropServices;
using Kakitori.Core;

namespace Kakitori;

/// <summary>
/// どのアプリを使っていても効くショートカットキー。起動し直さずに登録し直せる。
/// RegisterHotKey は Alt の左右を区別できないので、右Alt の組み合わせだけは低レベルキーボードフックで受け取る。
/// </summary>
internal sealed class Hotkey : NativeWindow, IDisposable
{
    private const int Id = 1;
    private const int WmHotkey = 0x0312;
    private const uint ModAlt = 0x1, ModControl = 0x2, ModShift = 0x4, ModNoRepeat = 0x4000;

    private RightAltHook? hook;

    public event Action? Pressed;
    public bool IsRegistered { get; private set; }

    public Hotkey() => CreateHandle(new CreateParams());

    /// <summary>今の登録を外して、登録し直す。ほかのアプリが使っていると false（右Alt の組み合わせは分からない）</summary>
    public bool Register(HotkeyChoice choice)
    {
        Unregister();
        if (choice.RightAlt)
        {
            var window = Handle;
            hook = RightAltHook.Start(choice, () => PostMessage(window, WmHotkey, Id, 0));
            return IsRegistered = hook is not null;
        }
        var modifiers = ModNoRepeat | (choice.Control ? ModControl : 0) | (choice.Alt ? ModAlt : 0)
                        | (choice.Shift ? ModShift : 0);
        return IsRegistered = RegisterHotKey(Handle, Id, modifiers, (uint)choice.Key);
    }

    public void Unregister()
    {
        if (hook is not null) hook.Dispose();
        else if (IsRegistered) UnregisterHotKey(Handle, Id);
        hook = null;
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
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr window, int message, nint wParam, nint lParam);

    /// <summary>
    /// 右Alt を押したままのキーだけを受け取り、ほかのアプリへは渡さない。
    /// フックが遅れると PC 全体の入力が遅れるので、画面とは別のスレッドで動かす。
    /// </summary>
    private sealed class RightAltHook : IDisposable
    {
        private const int WhKeyboardLl = 13;
        private const int WmKeyDown = 0x100, WmKeyUp = 0x101, WmSysKeyDown = 0x104, WmSysKeyUp = 0x105, WmQuit = 0x12;
        /// <summary>どのキーにも割り当てられていない番号</summary>
        private const byte UnusedKey = 0xE8;
        /// <summary>押し続けたときの繰り返しの間隔は、これより短い（ミリ秒）</summary>
        private const uint RepeatGap = 1500;

        private readonly HotkeyChoice choice;
        private readonly Action pressed;
        private readonly HookProc proc;
        private readonly ManualResetEventSlim ready = new();
        private readonly Thread thread;
        private uint threadId;
        private IntPtr handle;
        /// <summary>キーを受け取ってから離すまで</summary>
        private bool held;
        private uint lastDown;

        private RightAltHook(HotkeyChoice choice, Action pressed)
        {
            this.choice = choice;
            this.pressed = pressed;
            proc = OnKey;
            thread = new Thread(Run) { IsBackground = true, Name = "right-alt-hotkey" };
        }

        public static RightAltHook? Start(HotkeyChoice choice, Action pressed)
        {
            var hook = new RightAltHook(choice, pressed);
            hook.thread.Start();
            hook.ready.Wait();
            if (hook.handle != IntPtr.Zero) return hook;
            hook.thread.Join();
            return null;
        }

        private void Run()
        {
            threadId = GetCurrentThreadId();
            handle = SetWindowsHookEx(WhKeyboardLl, proc, GetModuleHandle(null), 0);
            // 終了の依頼を受けられるように、知らせる前にメッセージの待ち行列を作る
            PeekMessage(out _, IntPtr.Zero, 0, 0, 0);
            var installed = handle != IntPtr.Zero;
            ready.Set();
            if (!installed) return;
            while (GetMessage(out _, IntPtr.Zero, 0, 0) > 0) { }
            UnhookWindowsHookEx(handle);
        }

        public void Dispose()
        {
            PostThreadMessage(threadId, WmQuit, 0, 0);
            thread.Join();
            ready.Dispose();
        }

        private nint OnKey(int code, nint message, nint data)
        {
            if (code >= 0)
            {
                var input = Marshal.PtrToStructure<KeyboardData>(data);
                if (input.Key == choice.Key)
                {
                    if (message is WmKeyDown or WmSysKeyDown)
                    {
                        if (held && input.Time - lastDown < RepeatGap)
                        {
                            lastDown = input.Time;
                            return 1;
                        }
                        held = Matches();
                        if (held)
                        {
                            lastDown = input.Time;
                            // Alt だけを押して離したと扱われると、使っているアプリのメニューに移るので、別のキーを挟む
                            ThreadPool.QueueUserWorkItem(_ => Mask());
                            pressed();
                            return 1;
                        }
                    }
                    else if (held && message is WmKeyUp or WmSysKeyUp)
                    {
                        held = false;
                        return 1;
                    }
                }
            }
            return CallNextHookEx(IntPtr.Zero, code, message, data);
        }

        private bool Matches() =>
            IsDown(Keys.RMenu) && IsDown(Keys.ControlKey) == choice.Control && IsDown(Keys.ShiftKey) == choice.Shift
            && !IsDown(Keys.LWin) && !IsDown(Keys.RWin);

        private static bool IsDown(Keys key) => (GetAsyncKeyState((int)key) & 0x8000) != 0;

        private static void Mask()
        {
            keybd_event(UnusedKey, 0, 0, 0);
            keybd_event(UnusedKey, 0, 2, 0); // KEYEVENTF_KEYUP
        }

        private delegate nint HookProc(int code, nint message, nint data);

        [StructLayout(LayoutKind.Sequential)]
        private struct KeyboardData
        {
            public int Key, Scan, Flags;
            public uint Time;
            public nint ExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Msg
        {
            public IntPtr Window;
            public uint Message;
            public nint WParam, LParam;
            public uint Time;
            public int X, Y;
        }

        [DllImport("user32.dll")] private static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint thread);
        [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr hook);
        [DllImport("user32.dll")] private static extern nint CallNextHookEx(IntPtr hook, int code, nint message, nint data);
        [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll")] private static extern void keybd_event(byte key, byte scan, uint flags, nint extra);
        [DllImport("user32.dll")] private static extern int GetMessage(out Msg message, IntPtr window, uint min, uint max);
        [DllImport("user32.dll")] private static extern bool PeekMessage(out Msg message, IntPtr window, uint min, uint max, uint remove);
        [DllImport("user32.dll")] private static extern bool PostThreadMessage(uint thread, int message, nint wParam, nint lParam);
        [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string? name);
    }
}
