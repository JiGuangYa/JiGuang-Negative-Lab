# Only called by the disposable hosted runner. DWM does not paint a backdrop
# for pixels outside a monitor. Request a temporary mode without persisting it.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class JNLTestDisplay {
    [StructLayout(LayoutKind.Explicit, Size=220)]
    public struct Mode {
        [FieldOffset(68)] public ushort size;
        [FieldOffset(72)] public uint fields;
        [FieldOffset(172)] public int width;
        [FieldOffset(176)] public int height;
    }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern bool EnumDisplaySettings(string name, int number, ref Mode mode);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern int ChangeDisplaySettings(ref Mode mode, int flags);
    static Mode original = new Mode { size=220 };
    static bool changed;
    public static void Expand() {
        if (!EnumDisplaySettings(null,-1,ref original)) return;
        Console.WriteLine($"Original desktop {original.width} x {original.height}");
        if (original.width >= 1600 && original.height >= 1000) return;
        Mode candidate = new Mode { size=220 };
        for (int i=0; EnumDisplaySettings(null,i,ref candidate); ++i) {
            if (candidate.width < 1600 || candidate.height < 1000) continue;
            candidate.fields = 0x180000; // DM_PELSWIDTH | DM_PELSHEIGHT
            if (ChangeDisplaySettings(ref candidate,4) == 0) {
                Console.WriteLine($"Temporary desktop {candidate.width} x {candidate.height}");
                changed = true;
                return;
            }
        }
        Console.WriteLine("No larger mode available. The host will use the solid off-screen backdrop.");
    }
    public static void Restore() {
        if (changed && ChangeDisplaySettings(ref original,0) != 0)
            throw new Exception("Could not restore the runner display mode");
    }
}
'@
