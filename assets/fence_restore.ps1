# 恢复被「桌面整理」隐藏的系统桌面图标
$cs = @'
using System;
using System.Runtime.InteropServices;
public class FenceRestore {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string win);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr h, int cmd);
    public static void Go() {
        IntPtr p = FindWindowEx(IntPtr.Zero, IntPtr.Zero, "Progman", null);
        IntPtr d = FindWindowEx(p, IntPtr.Zero, "SHELLDLL_DefView", null);
        if (d == IntPtr.Zero) {
            IntPtr w = IntPtr.Zero;
            while ((w = FindWindowEx(IntPtr.Zero, w, "WorkerW", null)) != IntPtr.Zero) {
                d = FindWindowEx(w, IntPtr.Zero, "SHELLDLL_DefView", null);
                if (d != IntPtr.Zero) break;
            }
        }
        if (d != IntPtr.Zero) {
            IntPtr lv = FindWindowEx(d, IntPtr.Zero, "SysListView32", null);
            if (lv != IntPtr.Zero) ShowWindow(lv, 5);
        }
    }
}
'@
Add-Type -TypeDefinition $cs
[FenceRestore]::Go()