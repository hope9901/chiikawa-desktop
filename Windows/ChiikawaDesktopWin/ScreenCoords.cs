using System;
using System.Runtime.InteropServices;

namespace ChiikawaDesktopWin;

/// Single source of truth for converting Win32 / WinForms screen pixels into WPF DIPs.
///
/// The overlay window and all physics run in WPF device-independent units (DIPs):
/// SystemParameters.VirtualScreen* are DIPs. Forms.Screen bounds and GetWindowRect,
/// however, are *pixels*. At 100% display scaling both are identical, which is why
/// the app worked on a 100% Windows 10 desktop. At 125%/150%/200% (the default on most
/// Windows 11 laptops) mixing them put the desktop floor at Y=0, so characters stood
/// at the very bottom of the screen hidden behind the taskbar, and window-top
/// platforms were placed at wrong positions.
///
/// The process is System-DPI aware (app.manifest), so every pixel coordinate the OS
/// hands us is in the system-DPI space and one constant factor converts it.
internal static class ScreenCoords
{
    /// Pixels per DIP (1.0 = 100%, 1.5 = 150% ...). Fixed for the process lifetime
    /// for a system-DPI-aware process.
    public static double Scale { get; } = DetectScale();

    public static double PxToDip(double px) => px / Scale;

    private static double DetectScale()
    {
        try
        {
            uint dpi = GetDpiForSystem(); // Windows 10 1607+
            if (dpi >= 48) return dpi / 96.0;
        }
        catch
        {
            // Older Windows: fall through.
        }

        try
        {
            IntPtr hdc = GetDC(IntPtr.Zero);
            if (hdc != IntPtr.Zero)
            {
                int dpi = GetDeviceCaps(hdc, LOGPIXELSX);
                ReleaseDC(IntPtr.Zero, hdc);
                if (dpi >= 48) return dpi / 96.0;
            }
        }
        catch
        {
            // ignore
        }
        return 1.0;
    }

    private const int LOGPIXELSX = 88;
    [DllImport("user32.dll")] private static extern uint GetDpiForSystem();
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll")] private static extern int GetDeviceCaps(IntPtr hdc, int nIndex);
}
