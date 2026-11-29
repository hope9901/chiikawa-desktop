using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;

namespace ChiikawaDesktopWin;

/// Unpacks the sprites, songs and spec files that are embedded in the single-file EXE
/// into %LOCALAPPDATA%\ChiikawaDesktop\resources\<version>-<build>\ on first launch.
///
/// Why: the EXE used to be built with IncludeAllContentForSelfExtract, which made the
/// .NET host silently unpack ~400 files / ~156 MB (the whole runtime) into %TEMP% before
/// ANY app code ran. On PCs with real-time antivirus scanning that could take minutes or
/// be blocked, so the process sat in Task Manager with no window, no log and no
/// %LOCALAPPDATA%\ChiikawaDesktop folder. Now managed code runs directly from the
/// bundle, and only ~10 MB of our own assets are unpacked here, by our code, with logging.
internal static class AppResources
{
    private const string Prefix = "res/";

    /// Folder that contains spec/ and assets/, or null when resources are plain files
    /// next to the EXE (development / portable builds).
    public static string? Root { get; private set; }

    public static void EnsureExtracted()
    {
        var asm = typeof(AppResources).Assembly;
        var names = asm.GetManifestResourceNames()
            .Where(n => n.StartsWith(Prefix, StringComparison.Ordinal))
            .ToArray();
        if (names.Length == 0)
        {
            DiagnosticsLog.Write("Resources", new[] { $"Using files next to the EXE: {AppContext.BaseDirectory}" });
            return;
        }

        string version = asm.GetName().Version?.ToString() ?? "0";
        string build = asm.ManifestModule.ModuleVersionId.ToString("N")[..8];
        string baseDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "ChiikawaDesktop", "resources");
        string target = Path.Combine(baseDir, $"{version}-{build}");
        string marker = Path.Combine(target, ".complete");

        if (File.Exists(marker))
        {
            Root = target;
            DiagnosticsLog.Write("Resources", new[] { $"Already unpacked: {target}" });
            return;
        }

        var sw = Stopwatch.StartNew();
        string temp = $"{target}.tmp-{Environment.ProcessId}";
        if (Directory.Exists(temp)) Directory.Delete(temp, recursive: true);
        Directory.CreateDirectory(temp);

        long bytes = 0;
        foreach (string name in names)
        {
            // Normalise both '/' and '\' (RecursiveDir uses the build OS separator).
            string relative = name.Substring(Prefix.Length).Replace('\\', '/');
            string path = Path.Combine(temp, relative.Replace('/', Path.DirectorySeparatorChar));
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            using var src = asm.GetManifestResourceStream(name)!;
            using var dst = File.Create(path);
            src.CopyTo(dst);
            bytes += dst.Length;
        }
        File.WriteAllText(Path.Combine(temp, ".complete"), DateTime.Now.ToString("O"));

        if (Directory.Exists(target)) Directory.Delete(target, recursive: true);
        Directory.Move(temp, target);
        Root = target;

        DiagnosticsLog.Write("Resources", new[]
        {
            $"Unpacked {names.Length} files ({bytes / 1024} KB) in {sw.ElapsedMilliseconds} ms to {target}"
        });

        // Remove resources of older versions (best effort).
        try
        {
            foreach (var dir in Directory.GetDirectories(baseDir))
            {
                if (!string.Equals(dir, target, StringComparison.OrdinalIgnoreCase))
                {
                    try { Directory.Delete(dir, recursive: true); } catch { /* in use */ }
                }
            }
        }
        catch { /* ignore */ }
    }
}
