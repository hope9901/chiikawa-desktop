// Test helper (loaded by PowerShell): lists top-level windows.
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class W {
  delegate bool P(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(P p, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  public static List<string> List(bool all) { var r=new List<string>();
    EnumWindows((h,l)=>{ bool v=IsWindowVisible(h); if(!v&&!all) return true; uint pid; GetWindowThreadProcessId(h,out pid);
      var c=new StringBuilder(256); GetClassName(h,c,256); var t=new StringBuilder(256); GetWindowText(h,t,256);
      r.Add(pid+"|"+(v?"visible":"hidden")+"|"+c+"|"+t+"|"+h.ToInt64()); return true; }, IntPtr.Zero); return r; }
}
