using System;
using System.Collections.Generic;
using System.Threading;

namespace ChiikawaDesktopWin;

internal static class DiagnosticsLog
{
    public static void Write(string section, IEnumerable<string> lines)
    {
        foreach (var l in lines) Console.WriteLine($"[{section}] {l}");
    }
}

internal static class Probe
{
    [STAThread]
    private static void Main(string[] args)
    {
        AgentAppLauncher.OpenApp(args[0]);
        Thread.Sleep(4000); // OpenApp works on a background thread
    }
}
