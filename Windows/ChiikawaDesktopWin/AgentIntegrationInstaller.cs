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
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop",
        "StopFailure", "PreCompact", "PermissionRequest", "Notification"
    };

    private static readonly string[] CodexEvents =
    {
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop"
    };

    private static readonly HashSet<string> CodexMatcherEvents = new(StringComparer.Ordinal)
    {
        "PreToolUse", "PostToolUse", "PermissionRequest"
    };

    private const string ClaudeHookMarker = "claude-code/hook.";
    private const string CodexHookMarker = "codex/hook.";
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
    private static string CodexHooksPath => Path.Combine(UserHome, ".codex", "hooks.json");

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

            if (!UserPreferencesStore.Shared.OptOutCodexAutoConnect &&
                Directory.Exists(Path.GetDirectoryName(CodexHooksPath)!))
            {
                InstallCodexHooks();
            }
        }
        catch (Exception ex)
        {
            DiagnosticsLog.Write("AgentInstaller", new[] { $"AutoConfigure warning: {ex.Message}" });
        }
    }

    public bool IsClaudeHooksInstalled() => HasCommandHook(ClaudeSettingsPath, ClaudeHookMarker);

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

    public void InstallClaudeHooks() =>
        InstallCommandHooks(ClaudeSettingsPath, Path.Combine("claude-code", "hook.ps1"), ClaudeHookMarker, ClaudeEvents, null);

    public void UninstallClaudeHooks() => UninstallCommandHooks(ClaudeSettingsPath, ClaudeHookMarker);

    public bool IsCodexHooksInstalled() => HasCommandHook(CodexHooksPath, CodexHookMarker);

    public void ToggleCodexHooks()
    {
        if (IsCodexHooksInstalled())
        {
            UserPreferencesStore.Shared.OptOutCodexAutoConnect = true;
            UninstallCodexHooks();
        }
        else
        {
            UserPreferencesStore.Shared.OptOutCodexAutoConnect = false;
            InstallCodexHooks();
        }
    }

    public void InstallCodexHooks() =>
        InstallCommandHooks(CodexHooksPath, Path.Combine("codex", "hook.ps1"), CodexHookMarker, CodexEvents, CodexMatcherEvents);

    public void UninstallCodexHooks() => UninstallCommandHooks(CodexHooksPath, CodexHookMarker);

    private static bool HasCommandHook(string configPath, string marker)
    {
        var root = LoadJsonObject(configPath);
        if (root?["hooks"] is not JsonObject hooks) return false;
        foreach (var kv in hooks)
        {
            if (kv.Value is not JsonArray entries) continue;
            foreach (var entry in entries)
            {
                if (entry?["hooks"] is not JsonArray sub) continue;
                foreach (var h in sub)
                {
                    string cmd = (h?["command"]?.GetValue<string>() ?? "").Replace('\\', '/');
                    if (cmd.Contains(marker, StringComparison.OrdinalIgnoreCase))
                    {
                        return true;
                    }
                }
            }
        }
        return false;
    }

    private void InstallCommandHooks(
        string configPath,
        string relativeScriptPath,
        string marker,
        IEnumerable<string> events,
        HashSet<string>? matcherEvents)
    {
        string hookScript = Path.Combine(IntegrationsRoot, relativeScriptPath);
        if (!File.Exists(hookScript)) return;

        if (IsUnreadable(configPath)) return;
        var root = LoadJsonObject(configPath) ?? new JsonObject();
        var hooks = root["hooks"] as JsonObject ?? new JsonObject();
        StripCommandHooks(hooks, marker);

        foreach (var ev in events)
        {
            string cmd = $"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"{hookScript}\" {ev}";
            var entry = new JsonObject
            {
                ["hooks"] = new JsonArray
                {
                    new JsonObject { ["type"] = "command", ["command"] = cmd }
                }
            };
            if (matcherEvents != null && matcherEvents.Contains(ev))
            {
                entry["matcher"] = "";
            }
            var arr = hooks[ev] as JsonArray ?? new JsonArray();
            arr.Add(entry);
            hooks[ev] = arr;
        }

        root["hooks"] = hooks;
        SaveJsonObject(configPath, root);
    }

    private static void UninstallCommandHooks(string configPath, string marker)
    {
        var root = LoadJsonObject(configPath);
        if (root?["hooks"] is not JsonObject hooks) return;
        StripCommandHooks(hooks, marker);
        if (hooks.Count == 0) root.Remove("hooks");
        SaveJsonObject(configPath, root);
    }

    private static void StripCommandHooks(JsonObject hooks, string marker)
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
                        string cmd = (h?["command"]?.GetValue<string>() ?? "").Replace('\\', '/');
                        if (cmd.Contains(marker, StringComparison.OrdinalIgnoreCase))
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

        if (IsUnreadable(AntigravityHooksPath)) return;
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
            ["PreToolUse"] = new JsonArray
            {
                new JsonObject
                {
                    ["matcher"] = "ask_question",
                    ["hooks"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["type"] = "command",
                            ["command"] = $"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"{hookScript}\" PreToolUse",
                            ["timeout"] = 5
                        }
                    }
                }
            },
            ["PostToolUse"] = new JsonArray
            {
                new JsonObject
                {
                    ["matcher"] = "ask_question",
                    ["hooks"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["type"] = "command",
                            ["command"] = $"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"{hookScript}\" PostToolUse",
                            ["timeout"] = 5
                        }
                    }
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

    /// True when the user's file has content we cannot parse (a typo, comments, or a file
    /// another program is writing). Installing hooks then would replace every setting in it.
    private static bool IsUnreadable(string path)
    {
        try
        {
            if (!File.Exists(path) || string.IsNullOrWhiteSpace(File.ReadAllText(path))) return false;
        }
        catch
        {
            // Locked or access denied: also do not touch it.
        }
        if (LoadJsonObject(path) != null) return false;
        DiagnosticsLog.Write("AgentInstaller", new[] { $"Not connected: {path} is not valid JSON. The file was left unchanged." });
        return true;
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
