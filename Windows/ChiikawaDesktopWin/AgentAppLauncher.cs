using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;

namespace ChiikawaDesktopWin;

/// Opens or brings to front the desktop app / terminal prompt / web URL associated
/// with a linked AI tool when the user single-clicks that tool's mapped character.
public static class AgentAppLauncher
{
    private const int SW_RESTORE = 9;

    private static readonly string[] TerminalAndIdeNames =
    {
        "WindowsTerminal", "wezterm-gui", "Warp", "Cursor", "Code", "pwsh", "powershell", "cmd"
    };

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    /// Runs on its own STA thread: looking up installed apps goes through the Windows
    /// shell (COM) and must not stall the character animation.
    public static void OpenApp(string rawTool)
    {
        var thread = new Thread(() =>
        {
            try
            {
                Open(UserPreferencesStore.CanonicalToolKey(rawTool));
            }
            catch (Exception ex)
            {
                DiagnosticsLog.Write("AgentLauncher", new[] { $"{rawTool}: {ex.Message}" });
            }
        })
        { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
    }

    private static void Open(string tool)
    {
        string action = tool switch
        {
            "chatgpt" => OpenAppOrUrl("ChatGPT", "https://chatgpt.com"),
            "antigravity" => OpenAppOrUrl("Antigravity", "https://gemini.google.com"),
            "claude" => OpenClaude(),
            _ => ""
        };
        if (action.Length > 0)
        {
            DiagnosticsLog.Write("AgentLauncher", new[] { $"{tool}: {action}" });
        }
    }

    private static string OpenAppOrUrl(string appName, string url)
    {
        if (FocusFirst(p => p.ProcessName.Contains(appName, StringComparison.OrdinalIgnoreCase))) return "focused window";
        if (LaunchInstalledApp(appName)) return "launched installed app";
        ShellOpen(url);
        return "opened web page";
    }

    /// The Claude desktop app keeps running in the tray after its window is closed (and
    /// while it updates itself), and then none of its processes has a window to focus.
    /// That used to fall through to `cmd /k claude`. Starting the installed app again
    /// makes the running instance show its window, so cmd is only for CLI-only PCs.
    private static string OpenClaude()
    {
        var claude = Process.GetProcesses()
            .Where(p => p.ProcessName.Equals("claude", StringComparison.OrdinalIgnoreCase))
            .ToList();
        var desktop = claude.Where(IsClaudeDesktop).ToList();
        var desktopIds = desktop.Select(p => p.Id).ToHashSet();

        // 1. A Claude Code session running in a terminal / IDE: go to that window.
        //    (Sessions started by the desktop app belong to the desktop app instead.)
        var parents = SnapshotParentIds();
        bool terminalSession = false;
        foreach (var cli in claude.Where(p => !desktopIds.Contains(p.Id)))
        {
            var ancestors = Ancestors(cli.Id, parents);
            if (ancestors.Any(desktopIds.Contains)) continue;
            terminalSession = true;
            if (FocusHostWindow(ancestors)) return "focused terminal running Claude Code";
        }

        // 2. The desktop app, whether its window is open, hidden in the tray, or not started.
        foreach (var p in desktop)
        {
            if (Focus(p)) return "focused Claude app window";
        }
        if (!terminalSession || desktop.Count > 0)
        {
            if (LaunchInstalledApp("Claude")) return "opened installed Claude app";
            // The Start menu entry can be missing for a moment while Claude updates itself.
            if (desktop.Any(RestartExecutable)) return "reopened running Claude app";
        }

        // 3. No desktop app: a terminal or IDE that is already open, then a new prompt.
        foreach (var name in TerminalAndIdeNames)
        {
            if (FocusFirst(p => p.ProcessName.Equals(name, StringComparison.OrdinalIgnoreCase))) return $"focused {name}";
        }
        if (LaunchInstalledApp("Claude")) return "opened installed Claude app";
        if (IsClaudeCliInstalled())
        {
            LaunchClaudePrompt();
            return "started a Claude Code prompt";
        }
        ShellOpen("https://claude.ai");
        return "opened claude.ai (no app or CLI found)";
    }

    /// The desktop app (Electron) and the Claude Code CLI are both named claude.exe;
    /// only the desktop app has resources\app.asar next to it.
    private static bool IsClaudeDesktop(Process p)
    {
        try
        {
            string? dir = Path.GetDirectoryName(p.MainModule?.FileName);
            if (dir == null) return false;
            return File.Exists(Path.Combine(dir, "resources", "app.asar"))
                || dir.Contains(@"\AnthropicClaude\", StringComparison.OrdinalIgnoreCase)
                || dir.Contains(@"\WindowsApps\Claude_", StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    /// Starting a second copy of a running Electron app makes the first one show its window.
    private static bool RestartExecutable(Process p)
    {
        try
        {
            Process.Start(new ProcessStartInfo(p.MainModule!.FileName) { UseShellExecute = true });
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static bool IsClaudeCliInstalled()
    {
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (File.Exists(Path.Combine(home, ".local", "bin", "claude.exe"))) return true;
        return (Environment.GetEnvironmentVariable("PATH") ?? "")
            .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Any(dir => new[] { "claude.exe", "claude.cmd" }.Any(f => File.Exists(Path.Combine(dir.Trim('"', ' '), f))));
    }

    /// Starts an installed app by its Start menu name. This covers both classic installers
    /// and Microsoft Store style (MSIX) packages, whose path changes with every update.
    private static bool LaunchInstalledApp(string name)
    {
        try
        {
            var shellType = Type.GetTypeFromProgID("Shell.Application");
            if (shellType == null) return false;
            dynamic shell = Activator.CreateInstance(shellType)!;
            foreach (dynamic item in shell.NameSpace("shell:AppsFolder").Items())
            {
                if (!string.Equals((string)item.Name, name, StringComparison.OrdinalIgnoreCase)) continue;
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"shell:AppsFolder\\{(string)item.Path}\"") { UseShellExecute = true });
                return true;
            }
        }
        catch (Exception ex)
        {
            DiagnosticsLog.Write("AgentLauncher", new[] { $"Could not start {name}: {ex.Message}" });
        }
        return false;
    }

    private static bool FocusFirst(Func<Process, bool> match)
    {
        foreach (var p in Process.GetProcesses())
        {
            try
            {
                if (match(p) && Focus(p)) return true;
            }
            catch
            {
                // Process exited or is inaccessible: keep looking.
            }
        }
        return false;
    }

    private static bool FocusHostWindow(IEnumerable<int> processIds)
    {
        foreach (int id in processIds)
        {
            try
            {
                var p = Process.GetProcessById(id);
                // Explorer started the terminal; its windows are folders, not the terminal.
                if (p.ProcessName.Equals("explorer", StringComparison.OrdinalIgnoreCase)) return false;
                if (Focus(p)) return true;
            }
            catch
            {
                return false;
            }
        }
        return false;
    }

    private static bool Focus(Process p)
    {
        IntPtr hWnd;
        try { hWnd = p.MainWindowHandle; }
        catch { return false; }
        if (hWnd == IntPtr.Zero) return false;
        if (IsIconic(hWnd)) ShowWindow(hWnd, SW_RESTORE);
        SetForegroundWindow(hWnd);
        return true;
    }

    private static void ShellOpen(string url)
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

    #region Process tree

    /// The process itself, then its parent, grandparent, ...
    private static List<int> Ancestors(int id, Dictionary<int, int> parents)
    {
        var chain = new List<int>();
        while (id > 4 && !chain.Contains(id))
        {
            chain.Add(id);
            if (!parents.TryGetValue(id, out id)) break;
        }
        return chain;
    }

    private static Dictionary<int, int> SnapshotParentIds()
    {
        var map = new Dictionary<int, int>();
        IntPtr snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snapshot == INVALID_HANDLE_VALUE) return map;
        try
        {
            var entry = new PROCESSENTRY32 { dwSize = (uint)Marshal.SizeOf<PROCESSENTRY32>() };
            for (bool ok = Process32First(snapshot, ref entry); ok; ok = Process32Next(snapshot, ref entry))
            {
                map[(int)entry.th32ProcessID] = (int)entry.th32ParentProcessID;
            }
        }
        finally
        {
            CloseHandle(snapshot);
        }
        return map;
    }

    private const uint TH32CS_SNAPPROCESS = 0x2;
    private static readonly IntPtr INVALID_HANDLE_VALUE = new(-1);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PROCESSENTRY32
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")]
    private static extern bool Process32First(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")]
    private static extern bool Process32Next(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr hObject);

    #endregion
}
