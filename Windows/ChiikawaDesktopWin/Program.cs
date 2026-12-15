using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Windows;
using System.Windows.Threading;

namespace ChiikawaDesktopWin;

public static class Program
{
    private const string SingleInstanceMutexName = @"Local\ChiikawaDesktop_SingleInstance_Mutex";

    [STAThread]
    public static void Main()
    {
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
            ReportFatalError(e.ExceptionObject as Exception);

        // Logged before anything else, so even a launch that stops early leaves a trace.
        DiagnosticsLog.Write("Launch", new[]
        {
            $"PID {Environment.ProcessId}",
            $"Version {typeof(Program).Assembly.GetName().Version}",
        });

        using var singleInstanceMutex = new Mutex(initiallyOwned: false, name: SingleInstanceMutexName);
        if (!TryAcquire(singleInstanceMutex, TimeSpan.Zero))
        {
            if (TryWakeRestingInstance())
            {
                DiagnosticsLog.Write("Already running", new[] { "Woke up resting instance (spawned default startup characters)." });
                return;
            }
            if (!HandleAlreadyRunning(singleInstanceMutex))
            {
                return;
            }
        }

        try
        {
            // If "start at login" was enabled from an older copy of the EXE, point it at this one.
            LaunchAtLoginManager.Shared.RefreshPathIfEnabled();

            var app = new Application
            {
                ShutdownMode = ShutdownMode.OnMainWindowClose
            };
            app.DispatcherUnhandledException += OnDispatcherUnhandledException;

            AppResources.EnsureExtracted();

            DiagnosticsLog.Write("Startup", new[] { "Loading spec/assets..." });
            var specBundle = SpecBundle.LoadDefault();
            DiagnosticsLog.Write("Startup", new[] { $"Spec loaded from {specBundle.ProjectRootDirectory}", "Creating overlay window..." });
            var window = new OverlayWindow(specBundle);
            app.Run(window);
        }
        catch (Exception ex)
        {
            // Previously a startup failure (e.g. missing spec/assets next to the EXE)
            // made the process exit silently, which looked like "the app won't install/run".
            ReportFatalError(ex);
        }
        finally
        {
            try { singleInstanceMutex.ReleaseMutex(); } catch { /* not owned */ }
        }
    }

    private static bool TryAcquire(Mutex mutex, TimeSpan timeout)
    {
        try
        {
            return mutex.WaitOne(timeout);
        }
        catch (AbandonedMutexException)
        {
            // Previous owner was killed/crashed; we own it now.
            return true;
        }
    }

    private static bool TryWakeRestingInstance()
    {
        try
        {
            using var handler = new HttpClientHandler { UseProxy = false };
            using var client = new HttpClient(handler) { Timeout = TimeSpan.FromMilliseconds(800) };
            using var content = new StringContent("{}", Encoding.UTF8, "application/json");
            var response = client.PostAsync("http://127.0.0.1:47621/app/wake", content).GetAwaiter().GetResult();
            if (!response.IsSuccessStatusCode) return false;

            string body = response.Content.ReadAsStringAsync().GetAwaiter().GetResult();
            using var doc = JsonDocument.Parse(body);
            return doc.RootElement.TryGetProperty("wokeUp", out var wokeProp) && wokeProp.ValueKind == JsonValueKind.True;
        }
        catch
        {
            return false;
        }
    }

    /// Another ChiikawaDesktop already holds the single-instance mutex.
    /// Previously this launch exited silently. When the running copy is an older/broken
    /// version whose characters are not visible (e.g. the pre-1.5.4 high-DPI bug, or an
    /// old EXE started at login), that made the new version look like "it doesn't run".
    /// Now the user is told and can replace the running copy with this one.
    /// Returns true when this process may continue (mutex acquired).
    private static bool HandleAlreadyRunning(Mutex mutex)
    {
        var others = FindOtherInstances();
        DiagnosticsLog.Write("Already running", others.Count == 0
            ? new[] { "Mutex is held but no other ChiikawaDesktop process is visible." }
            : others.Select(DescribeProcess).ToArray());

        string details = others.Count == 0
            ? ""
            : "\n\n실행 중인 프로그램:\n" + string.Join("\n", others.Select(DescribeProcess));

        var answer = MessageBox.Show(
            "치이카와 데스크톱이 이미 실행 중입니다." + details +
            "\n\n캐릭터가 보이지 않는다면 이전 버전이 실행 중일 수 있습니다." +
            "\n기존 프로그램을 종료하고 이 버전으로 다시 시작할까요?",
            "ChiikawaDesktop",
            MessageBoxButton.YesNo,
            MessageBoxImage.Question);

        if (answer != MessageBoxResult.Yes) return false;

        foreach (var p in others)
        {
            try
            {
                p.Kill();
                p.WaitForExit(5000);
            }
            catch (Exception ex)
            {
                DiagnosticsLog.Write("Already running", new[] { $"Could not close PID {p.Id}: {ex.Message}" });
            }
        }

        if (TryAcquire(mutex, TimeSpan.FromSeconds(5)))
        {
            DiagnosticsLog.Write("Already running", new[] { "Replaced the running instance." });
            return true;
        }

        MessageBox.Show(
            "기존 프로그램을 종료하지 못했습니다.\n작업 관리자에서 ChiikawaDesktop을 종료한 뒤 다시 실행해 주세요.",
            "ChiikawaDesktop", MessageBoxButton.OK, MessageBoxImage.Warning);
        return false;
    }

    private static List<Process> FindOtherInstances()
    {
        int self = Environment.ProcessId;
        return Process.GetProcesses()
            .Where(p =>
            {
                try { return p.Id != self && p.ProcessName.StartsWith("ChiikawaDesktop", StringComparison.OrdinalIgnoreCase); }
                catch { return false; }
            })
            .ToList();
    }

    private static string DescribeProcess(Process p)
    {
        string path = "";
        string version = "";
        try
        {
            path = p.MainModule?.FileName ?? "";
            if (path.Length > 0)
                version = FileVersionInfo.GetVersionInfo(path).ProductVersion ?? "";
        }
        catch
        {
            // Access denied etc.
        }
        return $"- PID {p.Id} {p.ProcessName}{(version.Length > 0 ? $" v{version}" : "")}{(path.Length > 0 ? $" ({path})" : "")}";
    }

    private static void OnDispatcherUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        // Keep the desktop pet alive on non-fatal UI-thread errors; just log them.
        WriteLog(e.Exception);
        e.Handled = true;
    }

    private static string? WriteLog(Exception? ex)
    {
        try
        {
            string dir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ChiikawaDesktop");
            Directory.CreateDirectory(dir);
            string logPath = Path.Combine(dir, "error.log");
            File.AppendAllText(logPath,
                $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {Environment.OSVersion} ({(Environment.Is64BitProcess ? "x64" : "x86")})"
                + Environment.NewLine + ex + Environment.NewLine + Environment.NewLine);
            return logPath;
        }
        catch
        {
            return null;
        }
    }

    private static void ReportFatalError(Exception? ex)
    {
        string? logPath = WriteLog(ex);
        try
        {
            MessageBox.Show(
                "치이카와 데스크톱을 시작하지 못했습니다.\n\n" +
                (ex?.Message ?? "알 수 없는 오류") +
                (logPath != null ? $"\n\n자세한 로그: {logPath}" : ""),
                "ChiikawaDesktop",
                MessageBoxButton.OK,
                MessageBoxImage.Error);
        }
        catch
        {
            // Nothing else we can do.
        }
    }
}
