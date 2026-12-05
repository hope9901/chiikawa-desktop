using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace ChiikawaDesktopWin;

/// Automatically detects and configures bundled AI tool integrations (Claude Code hooks,
/// Antigravity hooks via native PowerShell hook.ps1, and ChatGPT browser extension folder).
public sealed class AgentIntegrationInstaller
{
    public static AgentIntegrationInstaller Shared { get; } = new();

    private static readonly string[] ClaudeEvents =
    {
        "UserPromptSubmit", "PreToolUse", "Stop",
        "StopFailure", "PreCompact", "PermissionRequest", "Notification"
    };

    private const string ClaudeHookMarker = "claude-code\\hook.";
    private const string ClaudeHookMarkerSlash = "claude-code/hook.";
    private const string AntigravityHookKey = "chiikawa-desktop";

    private AgentIntegrationInstaller() { }

    public string IntegrationsRoot
    {
        get
        {
            string[] candidates =
            {
                AppResources.Root != null ? Path.Combine(AppResources.Root, "integrations") : "",
                Path.Combine(AppContext.BaseDirectory, "integrations"),
                Path.Combine(Directory.GetCurrentDirectory(), "integrations")
            };
            foreach (var c in candidates)
            {
                if (!string.IsNullOrEmpty(c) && Directory.Exists(c)) return c;
            }
            return Path.Combine(AppResources.Root ?? AppContext.BaseDirectory, "integrations");
        }
    }

    private static string UserHome => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    private static string ClaudeSettingsPath => Path.Combine(UserHome, ".claude", "settings.json");
    private static string AntigravityHooksPath => Path.Combine(UserHome, ".gemini", "config", "hooks.json");

    public void AutoConfigureOnStartup()
    {
        try
        {
            if (!UserPreferencesStore.Shared.OptOutClaudeAutoConnect &&
                Directory.Exists(Path.GetDirectoryName(ClaudeSettingsPath)!))
            {
                InstallClaudeHooks();
            }

            if (!UserPreferencesStore.Shared.OptOutAntigravityAutoConnect &&
                Directory.Exists(Path.GetDirectoryName(AntigravityHooksPath)!))
            {
                InstallAntigravityHooks();
            }
        }
        catch (Exception ex)
        {
            DiagnosticsLog.Write("AgentInstaller", new[] { $"AutoConfigure warning: {ex.Message}" });
        }
    }

    public bool IsClaudeHooksInstalled()
    {
        var root = LoadJsonObject(ClaudeSettingsPath);
        if (root?["hooks"] is not JsonObject hooks) return false;
        foreach (var kv in hooks)
        {
            if (kv.Value is not JsonArray entries) continue;
            foreach (var entry in entries)
            {
                if (entry?["hooks"] is not JsonArray sub) continue;
                foreach (var h in sub)
                {
                    string cmd = h?["command"]?.GetValue<string>() ?? "";
                    if (cmd.Contains(ClaudeHookMarker, StringComparison.OrdinalIgnoreCase) ||
                        cmd.Contains(ClaudeHookMarkerSlash, StringComparison.OrdinalIgnoreCase))
                    {
                        return true;
                    }
                }
            }
        }
        return false;
    }

    public void ToggleClaudeHooks()
    {
        if (IsClaudeHooksInstalled())
        {
            UserPreferencesStore.Shared.OptOutClaudeAutoConnect = true;
            UninstallClaudeHooks();
        }
        else
        {
            UserPreferencesStore.Shared.OptOutClaudeAutoConnect = false;
            InstallClaudeHooks();
        }
    }

    public void InstallClaudeHooks()
    {
        string hookScript = Path.Combine(IntegrationsRoot, "claude-code", "hook.ps1");
        if (!File.Exists(hookScript)) return;

        var root = LoadJsonObject(ClaudeSettingsPath) ?? new JsonObject();
        var hooks = root["hooks"] as JsonObject ?? new JsonObject();
        StripClaudeChiikawaHooks(hooks);

        foreach (var ev in ClaudeEvents)
        {
            string cmd = $"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"{hookScript}\" {ev}";
            var arr = hooks[ev] as JsonArray ?? new JsonArray();
            arr.Add(new JsonObject
            {
                ["hooks"] = new JsonArray
                {
                    new JsonObject { ["type"] = "command", ["command"] = cmd }
                }
            });
            hooks[ev] = arr;
        }

        root["hooks"] = hooks;
        SaveJsonObject(ClaudeSettingsPath, root);
    }

    public void UninstallClaudeHooks()
    {
        var root = LoadJsonObject(ClaudeSettingsPath);
        if (root?["hooks"] is not JsonObject hooks) return;
        StripClaudeChiikawaHooks(hooks);
        if (hooks.Count == 0) root.Remove("hooks");
        SaveJsonObject(ClaudeSettingsPath, root);
    }

    private static void StripClaudeChiikawaHooks(JsonObject hooks)
    {
        foreach (var key in hooks.Select(k => k.Key).ToList())
        {
            if (hooks[key] is not JsonArray entries) continue;
            var kept = new JsonArray();
            foreach (var entry in entries)
            {
                bool isOurs = false;
                if (entry?["hooks"] is JsonArray sub)
                {
                    foreach (var h in sub)
                    {
                        string cmd = h?["command"]?.GetValue<string>() ?? "";
                        if (cmd.Contains(ClaudeHookMarker, StringComparison.OrdinalIgnoreCase) ||
                            cmd.Contains(ClaudeHookMarkerSlash, StringComparison.OrdinalIgnoreCase))
                        {
                            isOurs = true;
                            break;
                        }
                    }
                }
                if (!isOurs && entry != null) kept.Add(entry.DeepClone());
            }
            if (kept.Count == 0) hooks.Remove(key);
            else hooks[key] = kept;
        }
    }

    public bool IsAntigravityHooksInstalled()
    {
        var root = LoadJsonObject(AntigravityHooksPath);
        return root != null && root.ContainsKey(AntigravityHookKey);
    }

    public void ToggleAntigravityHooks()
    {
        if (IsAntigravityHooksInstalled())
        {
            UserPreferencesStore.Shared.OptOutAntigravityAutoConnect = true;
            UninstallAntigravityHooks();
        }
        else
        {
            UserPreferencesStore.Shared.OptOutAntigravityAutoConnect = false;
            InstallAntigravityHooks();
        }
    }

    public void InstallAntigravityHooks()
    {
        string hookScript = Path.Combine(IntegrationsRoot, "antigravity", "hook.ps1");
        if (!File.Exists(hookScript)) return;

        var root = LoadJsonObject(AntigravityHooksPath) ?? new JsonObject();
        root[AntigravityHookKey] = new JsonObject
        {
            ["enabled"] = true,
            ["SessionStart"] = new JsonArray
            {
                new JsonObject
                {
                    ["type"] = "command",
                    ["command"] = $"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"{hookScript}\" SessionStart",
                    ["timeout"] = 5
                }
            },
            ["PreInvocation"] = new JsonArray
            {
                new JsonObject
                {
                    ["type"] = "command",
                    ["command"] = $"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"{hookScript}\" PreInvocation",
                    ["timeout"] = 5
                }
            },
            ["Stop"] = new JsonArray
            {
                new JsonObject
                {
                    ["type"] = "command",
                    ["command"] = $"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"{hookScript}\" Stop",
                    ["timeout"] = 5
                }
            }
        };
        SaveJsonObject(AntigravityHooksPath, root);
    }

    public void UninstallAntigravityHooks()
    {
        var root = LoadJsonObject(AntigravityHooksPath);
        if (root == null) return;
        root.Remove(AntigravityHookKey);
        SaveJsonObject(AntigravityHooksPath, root);
    }

    public void OpenChatGPTExtensionFolder()
    {
        string folder = Path.Combine(IntegrationsRoot, "chatgpt-extension");
        if (Directory.Exists(folder))
        {
            try
            {
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
            }
            catch { }
        }
    }

    private static JsonObject? LoadJsonObject(string path)
    {
        try
        {
            if (!File.Exists(path)) return null;
            return JsonNode.Parse(File.ReadAllText(path)) as JsonObject;
        }
        catch
        {
            return null;
        }
    }

    private static void SaveJsonObject(string path, JsonObject obj)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, obj.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        }
        catch { }
    }
}
