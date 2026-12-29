# Only the workspace and the owned popup on this test process's window thread.
param([int] $ProcessId, [int] $Layout = 0, [switch] $Close)
$ErrorActionPreference = 'Stop'
$app = [Diagnostics.Process]::GetProcessById($ProcessId)
if ($app.MainModule.FileName -ne $env:JNL_TEST_EXE) { throw 'Unexpected test process' }
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class DisplayWindow {
    delegate bool Visit(IntPtr w, IntPtr context);
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int left, top, right, bottom; }
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr w, out int pid);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr w, StringBuilder s, int size);
    [DllImport("user32")] static extern bool EnumThreadWindows(uint thread, Visit f, IntPtr context);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32")] static extern bool GetWindowRect(IntPtr w, out Rect rect);
    [DllImport("user32")] static extern IntPtr GetWindow(IntPtr w, int cmd);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern bool SetProp(IntPtr w, string key, IntPtr value);
    [DllImport("user32")] static extern IntPtr SendMessageTimeout(IntPtr w, uint msg, IntPtr a, IntPtr b,
        uint flags, uint ms, out IntPtr result);

    static string ClassName(IntPtr w) {
        var name = new StringBuilder(100);
        GetClassName(w, name, name.Capacity);
        return name.ToString();
    }

    public static int Check(int pid, IntPtr main, int layout, bool close) {
        int owner;
        uint thread = GetWindowThreadProcessId(main, out owner);
        if (thread == 0 || owner != pid || ClassName(main) != "JiGuang.NegativeLab.Shell.v1" || !IsWindowVisible(main))
            throw new Exception("Missing test workspace");
        IntPtr result;
        if (layout != 0) {
            // WM_EXITSIZEMOVE or WM_DISPLAYCHANGE, never a system broadcast.
            if (!SetProp(main, "JNL.E2E.Displays", (IntPtr)layout) ||
                SendMessageTimeout(main, layout == 4 ? 0x232u : 0x7eu, IntPtr.Zero, IntPtr.Zero, 2, 5000, out result) == IntPtr.Zero)
                throw new Exception("Cannot notify the workspace");
            return 0;
        }

        int count = 0;
        IntPtr second = IntPtr.Zero;
        EnumThreadWindows(thread, delegate(IntPtr w, IntPtr data) {
            if (ClassName(w) == "JiGuang.NegativeLab.SecondDisplay") { second = w; count++; }
            return true;
        }, IntPtr.Zero);
        if (count == 0 && !close) return 0;
        Rect a, b;
        if (count != 1 || GetWindowThreadProcessId(second, out owner) != thread || owner != pid ||
            GetWindow(second, 4) != main || !IsWindowVisible(second) || !GetWindowRect(main, out a) ||
            !GetWindowRect(second, out b) || b.left < a.right || b.right <= b.left || b.bottom <= b.top)
            throw new Exception("Expected one visible, owned photo window clear of the workspace");
        if (close && SendMessageTimeout(second, 0x10, IntPtr.Zero, IntPtr.Zero, 2, 5000, out result) == IntPtr.Zero)
            throw new Exception("Cannot close the photo window");
        return count;
    }
}
'@
[DisplayWindow]::Check($ProcessId, $app.MainWindowHandle, $Layout, $Close.IsPresent)
