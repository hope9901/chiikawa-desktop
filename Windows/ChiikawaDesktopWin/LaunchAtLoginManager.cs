using System;
using System.Diagnostics;
using Microsoft.Win32;

namespace ChiikawaDesktopWin;

/// Manages Windows startup registration (HKCU\Software\Microsoft\Windows\CurrentVersion\Run)
/// so the user can toggle "시작프로그램 등록 (로그인 시 자동 실행)" directly from the tray/context menu.
public sealed class LaunchAtLoginManager
{
    public static LaunchAtLoginManager Shared { get; } = new();

    private const string RunRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string AppValueName = "ChiikawaDesktop";

    private LaunchAtLoginManager() { }

    public bool IsEnabled
    {
        get
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: false);
                return key?.GetValue(AppValueName) is string val && !string.IsNullOrWhiteSpace(val);
            }
            catch
            {
                return false;
            }
        }
    }

    public bool SetEnabled(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: true);
            if (key == null) return false;

            if (enabled)
            {
                string exePath = Environment.ProcessPath
                    ?? Process.GetCurrentProcess().MainModule?.FileName
                    ?? System.IO.Path.Combine(AppContext.BaseDirectory, "ChiikawaDesktop.exe");
                key.SetValue(AppValueName, $"\"{exePath}\"");
            }
            else
            {
                key.DeleteValue(AppValueName, throwOnMissingValue: false);
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    /// If start-at-login is enabled but points at a different EXE (e.g. an older download),
    /// re-point it to the EXE that is running now. Otherwise an old, possibly broken copy
    /// keeps starting at every login and blocks newer versions via the single-instance lock.
    public void RefreshPathIfEnabled()
    {
        try
        {
            string? current = Environment.ProcessPath;
            if (string.IsNullOrEmpty(current)) return;

            using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: true);
            if (key?.GetValue(AppValueName) is not string registered || string.IsNullOrWhiteSpace(registered)) return;

            string registeredPath = registered.Trim().Trim('"');
            if (!string.Equals(registeredPath, current, StringComparison.OrdinalIgnoreCase))
            {
                key.SetValue(AppValueName, $"\"{current}\"");
                DiagnosticsLog.Write("Launch at login", new[] { $"Updated path: {registeredPath} -> {current}" });
            }
        }
        catch
        {
            // Ignore: not critical.
        }
    }

    public bool Toggle()
    {
        SetEnabled(!IsEnabled);
        return IsEnabled;
    }
}
