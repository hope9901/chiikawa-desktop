using System;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;

namespace ChiikawaDesktopWin;

/// Opens or brings to front the desktop app / terminal prompt / web URL associated
/// with a linked AI tool when the user single-clicks that tool's mapped character.
public static class AgentAppLauncher
{
    private const int SW_RESTORE = 9;

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    public static void OpenApp(string rawTool)
    {
        string tool = UserPreferencesStore.CanonicalToolKey(rawTool);
        switch (tool)
        {
            case "chatgpt":
                if (FocusRunningProcess("ChatGPT")) return;
                OpenUrl("https://chatgpt.com");
                break;

            case "antigravity":
                if (FocusRunningProcess("Antigravity", "antigravity")) return;
                OpenUrl("https://gemini.google.com");
                break;

            case "claude":
                if (FocusRunningProcess("WindowsTerminal", "wezterm-gui", "Warp", "Cursor", "Code", "Claude", "pwsh", "powershell", "cmd")) return;
                LaunchClaudePrompt();
                break;
        }
    }

    private static bool FocusRunningProcess(params string[] processNames)
    {
        foreach (var name in processNames)
        {
            try
            {
                var proc = Process.GetProcesses()
                    .FirstOrDefault(p =>
                        p.MainWindowHandle != IntPtr.Zero &&
                        p.ProcessName.Contains(name, StringComparison.OrdinalIgnoreCase));
                if (proc != null)
                {
                    IntPtr hWnd = proc.MainWindowHandle;
                    if (IsIconic(hWnd)) ShowWindow(hWnd, SW_RESTORE);
                    SetForegroundWindow(hWnd);
                    return true;
                }
            }
            catch
            {
                // Ignore inaccessible processes
            }
        }
        return false;
    }

    private static void OpenUrl(string url)
    {
        try
        {
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        }
        catch
        {
            // Ignore launch failures
        }
    }

    private static void LaunchClaudePrompt()
    {
        try
        {
            Process.Start(new ProcessStartInfo("wt.exe", "cmd /k claude") { UseShellExecute = true });
            return;
        }
        catch
        {
            // Fall back to cmd.exe if Windows Terminal is not installed
        }

        try
        {
            Process.Start(new ProcessStartInfo("cmd.exe", "/k claude") { UseShellExecute = true });
        }
        catch
        {
            // Ignore launch failures
        }
    }
}
