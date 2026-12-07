using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace ChiikawaDesktopWin;

/// Persists user-configured default startup characters (multi-select up to 4 characters)
/// and default startup scale across app launches in %APPDATA%\ChiikawaDesktop\preferences.json.
public sealed class UserPreferencesStore
{
    public static UserPreferencesStore Shared { get; } = new();

    private sealed class PreferencesData
    {
        public List<string> StartupCharacters { get; set; } = new();
        public double StartupScale { get; set; } = 0.0;
        public Dictionary<string, string> AgentToolCharacterMap { get; set; } = new();
        public bool OptOutClaudeAutoConnect { get; set; }
        public bool OptOutAntigravityAutoConnect { get; set; }
        public bool OptOutCodexAutoConnect { get; set; }
    }

    private readonly string _prefsFilePath;
    private PreferencesData _data = new();

    private UserPreferencesStore()
    {
        string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        string dir = Path.Combine(appData, "ChiikawaDesktop");
        Directory.CreateDirectory(dir);
        _prefsFilePath = Path.Combine(dir, "preferences.json");
        Load();
    }

    private void Load()
    {
        try
        {
            if (File.Exists(_prefsFilePath))
            {
                _data = JsonSerializer.Deserialize<PreferencesData>(File.ReadAllText(_prefsFilePath)) ?? new PreferencesData();
            }
        }
        catch
        {
            _data = new PreferencesData();
        }
    }

    private void Save()
    {
        try
        {
            File.WriteAllText(_prefsFilePath, JsonSerializer.Serialize(_data, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch
        {
            // Ignore write errors
        }
    }

    public List<string> DefaultStartupCharacters(List<string> fallback)
    {
        return _data.StartupCharacters.Count > 0 ? _data.StartupCharacters : fallback;
    }

    public bool IsStartupCharacterSelected(string id, List<string> fallback)
    {
        return DefaultStartupCharacters(fallback).Contains(id);
    }

    public void ToggleStartupCharacter(string id, List<string> fallback, List<string> orderedValidIds)
    {
        var set = new HashSet<string>(DefaultStartupCharacters(fallback));
        if (set.Contains(id))
        {
            if (set.Count > 1) set.Remove(id);
        }
        else
        {
            set.Add(id);
        }
        _data.StartupCharacters = orderedValidIds.Where(set.Contains).ToList();
        Save();
    }

    public double DefaultStartupScale(double fallback)
    {
        return _data.StartupScale > 0.1 ? _data.StartupScale : fallback;
    }

    public void SetDefaultStartupScale(double scale)
    {
        _data.StartupScale = scale;
        Save();
    }

    public static string CanonicalToolKey(string rawTool)
    {
        return rawTool.Trim().ToLowerInvariant() switch
        {
            "claude" or "claude-code" or "claude_code" => "claude",
            "chatgpt" or "gpt" or "codex" or "openai" => "chatgpt",
            "antigravity" or "agy" or "gemini" or "gemini-cli" => "antigravity",
            var other => other
        };
    }

    public string MappedCharacterId(string rawTool, Dictionary<string, string>? specMapping, string fallback)
    {
        string key = CanonicalToolKey(rawTool);
        if (_data.AgentToolCharacterMap.TryGetValue(key, out var saved) && !string.IsNullOrWhiteSpace(saved))
        {
            return saved;
        }
        if (specMapping != null)
        {
            if (specMapping.TryGetValue(rawTool.Trim().ToLowerInvariant(), out var direct)) return direct;
            if (specMapping.TryGetValue(key, out var canonical)) return canonical;
            if (specMapping.TryGetValue("default", out var def)) return def;
        }
        return fallback;
    }

    public void SetMappedCharacterId(
        string rawTool,
        string characterId,
        IEnumerable<string>? allToolIds = null,
        Dictionary<string, string>? specMapping = null,
        string fallback = "hachiware")
    {
        string key = CanonicalToolKey(rawTool);
        if (characterId != "none")
        {
            var tools = allToolIds ?? new[] { "claude", "chatgpt", "antigravity" };
            foreach (var otherRaw in tools)
            {
                string otherKey = CanonicalToolKey(otherRaw);
                if (otherKey == key) continue;
                string otherCurrent = MappedCharacterId(otherKey, specMapping, fallback);
                if (otherCurrent == characterId)
                {
                    _data.AgentToolCharacterMap[otherKey] = "none";
                }
            }
        }
        _data.AgentToolCharacterMap[key] = characterId;
        Save();
    }

    public bool OptOutClaudeAutoConnect
    {
        get => _data.OptOutClaudeAutoConnect;
        set { _data.OptOutClaudeAutoConnect = value; Save(); }
    }

    public bool OptOutAntigravityAutoConnect
    {
        get => _data.OptOutAntigravityAutoConnect;
        set { _data.OptOutAntigravityAutoConnect = value; Save(); }
    }

    public bool OptOutCodexAutoConnect
    {
        get => _data.OptOutCodexAutoConnect;
        set { _data.OptOutCodexAutoConnect = value; Save(); }
    }

    public string? LinkedToolIdForCharacter(
        string characterId,
        IEnumerable<string>? allToolIds = null,
        Dictionary<string, string>? specMapping = null,
        string fallback = "hachiware")
    {
        var tools = allToolIds ?? new[] { "claude", "chatgpt", "antigravity" };
        foreach (var rawTool in tools)
        {
            string key = CanonicalToolKey(rawTool);
            if (MappedCharacterId(key, specMapping, fallback) == characterId)
            {
                return key;
            }
        }
        return null;
    }
}
