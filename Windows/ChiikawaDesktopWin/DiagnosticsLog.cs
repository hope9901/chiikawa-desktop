using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows;
using Forms = System.Windows.Forms;

namespace ChiikawaDesktopWin;

/// Writes %LOCALAPPDATA%\ChiikawaDesktop\startup.log on every launch (overwritten),
/// so "the app runs but nothing is visible" reports can be diagnosed:
/// DPI scale, monitor layout, overlay bounds, detected floors and character positions.
internal static class DiagnosticsLog
{
    public static string LogPath { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "ChiikawaDesktop", "startup.log");

    private static bool _started;
    private const long MaxLogBytes = 256 * 1024;

    /// Appends a section. Every process run starts with a header; the file is shared by
    /// all launches (so a second launch blocked by a running copy is also recorded) and
    /// is reset once it grows past 256 KB.
    public static void Write(string section, IEnumerable<string> lines)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(LogPath)!);
            var sb = new StringBuilder();
            if (!_started)
            {
                try
                {
                    if (File.Exists(LogPath) && new FileInfo(LogPath).Length > MaxLogBytes) File.Delete(LogPath);
                }
                catch { /* ignore */ }

                sb.AppendLine("==================================================");
                sb.AppendLine($"ChiikawaDesktop {typeof(DiagnosticsLog).Assembly.GetName().Version} (PID {Environment.ProcessId})");
                sb.AppendLine($"Time: {DateTime.Now:yyyy-MM-dd HH:mm:ss}");
                sb.AppendLine($"OS: {Environment.OSVersion} | 64bit process: {Environment.Is64BitProcess} | Arch: {System.Runtime.InteropServices.RuntimeInformation.OSArchitecture}");
                sb.AppendLine($"Exe: {Environment.ProcessPath}");
                sb.AppendLine($"Resources: {AppContext.BaseDirectory}");
                sb.AppendLine();
                _started = true;
            }
            sb.AppendLine($"[{DateTime.Now:HH:mm:ss}] [{section}]");
            foreach (var l in lines) sb.AppendLine("  " + l);
            sb.AppendLine();

            File.AppendAllText(LogPath, sb.ToString());
        }
        catch
        {
            // Diagnostics must never break the app.
        }
    }

    public static IEnumerable<string> DescribeDisplay(Window overlay)
    {
        string F(double v) => v.ToString("0.#", CultureInfo.InvariantCulture);
        yield return $"DPI scale (px per DIP): {F(ScreenCoords.Scale)}";
        yield return $"VirtualScreen (DIP): L={F(SystemParameters.VirtualScreenLeft)} T={F(SystemParameters.VirtualScreenTop)} W={F(SystemParameters.VirtualScreenWidth)} H={F(SystemParameters.VirtualScreenHeight)}";
        yield return $"Overlay window (DIP): L={F(overlay.Left)} T={F(overlay.Top)} W={F(overlay.Width)} H={F(overlay.Height)} Actual={F(overlay.ActualWidth)}x{F(overlay.ActualHeight)}";
        foreach (var s in Forms.Screen.AllScreens)
        {
            yield return $"Screen {s.DeviceName} primary={s.Primary} bounds(px)={s.Bounds} working(px)={s.WorkingArea}";
        }
    }

    public static IEnumerable<string> DescribeWorld(IEnumerable<PlatformSegment> platforms, IEnumerable<CharacterEntity> characters)
    {
        string F(double v) => v.ToString("0.#", CultureInfo.InvariantCulture);
        var list = platforms.ToList();
        foreach (var p in list.Where(p => p.IsFloor))
            yield return $"Floor {p.Id}: X {F(p.MinX)}..{F(p.MaxX)} Y={F(p.Y)}";
        yield return $"Window platforms: {list.Count(p => !p.IsFloor)}";
        foreach (var c in characters)
            yield return $"Character {c.Profile.Id}: state={c.State} X={F(c.X)} Y={F(c.Y)} size={F(c.Width)}x{F(c.SpriteBoundsHeight)} scale={F(c.ScaleFactor)}";
    }
}
