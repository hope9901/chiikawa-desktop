import Foundation

/// Persists user-configured default startup characters (multi-select up to 4 characters)
/// and default startup scale across app launches via `UserDefaults`.
public final class UserPreferencesStore {
    public static let shared = UserPreferencesStore()

    private let startupCharactersKey = "ChiikawaDesktop.DefaultStartupCharacters"
    private let startupScaleKey = "ChiikawaDesktop.DefaultStartupScale"
    private let toolCharacterMapKey = "ChiikawaDesktop.AgentToolCharacterMap"
    private let chatGPTDesktopWatcherEnabledKey = "ChiikawaDesktop.ChatGPTDesktopWatcherEnabled"
    private let askedAXForChatGPTKey = "ChiikawaDesktop.AskedAXForChatGPTWatcher"

    private init() {}

    /// Returns the list of character IDs to summon automatically at app launch.
    /// Falls back to `spec.populationLimits.initialSpawnCharacters` (e.g. `["hachiware"]`) if not customized yet.
    public func defaultStartupCharacters(fallback: [String]) -> [String] {
        if let saved = UserDefaults.standard.stringArray(forKey: startupCharactersKey), !saved.isEmpty {
            return saved
        }
        return fallback
    }

    public func isStartupCharacterSelected(id: String, fallback: [String]) -> Bool {
        return defaultStartupCharacters(fallback: fallback).contains(id)
    }

    /// Toggles a character ID in the default startup list (ensuring at least 1 character remains selected).
    public func toggleStartupCharacter(id: String, fallback: [String], orderedValidIDs: [String]) {
        var current = Set(defaultStartupCharacters(fallback: fallback))
        if current.contains(id) {
            if current.count > 1 {
                current.remove(id)
            }
        } else {
            current.insert(id)
        }
        let ordered = orderedValidIDs.filter { current.contains($0) }
        UserDefaults.standard.set(ordered, forKey: startupCharactersKey)
    }

    /// Returns the user's configured default startup scale, falling back to `spec.characterDimensions.scaleRange.default`.
    public func defaultStartupScale(fallback: Double) -> Double {
        if UserDefaults.standard.object(forKey: startupScaleKey) != nil {
            let val = UserDefaults.standard.double(forKey: startupScaleKey)
            if val > 0.1 { return val }
        }
        return fallback
    }

    public func setDefaultStartupScale(_ scale: Double) {
        UserDefaults.standard.set(scale, forKey: startupScaleKey)
    }

    // MARK: - AI Tool <-> Character Mapping

    public static func canonicalToolKey(_ rawTool: String) -> String {
        switch rawTool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "claude", "claude-code", "claude_code":
            return "claude"
        case "chatgpt", "gpt", "codex", "openai":
            return "chatgpt"
        case "antigravity", "agy", "gemini", "gemini-cli":
            return "antigravity"
        default:
            return rawTool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    public func toolCharacterMap() -> [String: String] {
        return (UserDefaults.standard.dictionary(forKey: toolCharacterMapKey) as? [String: String]) ?? [:]
    }

    public func mappedCharacterID(forTool rawTool: String, specMapping: [String: String], fallback: String) -> String {
        let key = Self.canonicalToolKey(rawTool)
        let saved = toolCharacterMap()
        if let userSelected = saved[key] {
            return userSelected // may be "none" or a character id
        }
        if let direct = specMapping[rawTool.lowercased()] {
            return direct
        }
        if let canonical = specMapping[key] {
            return canonical
        }
        return specMapping["default"] ?? fallback
    }

    public func setMappedCharacterID(
        _ characterID: String,
        forTool rawTool: String,
        allToolIDs: [String] = ["claude", "chatgpt", "antigravity"],
        specMapping: [String: String] = [:],
        fallback: String = "hachiware"
    ) {
        let key = Self.canonicalToolKey(rawTool)
        var map = toolCharacterMap()
        if characterID != "none" {
            for otherRaw in allToolIDs {
                let otherKey = Self.canonicalToolKey(otherRaw)
                if otherKey == key { continue }
                let otherCurrent = mappedCharacterID(forTool: otherKey, specMapping: specMapping, fallback: fallback)
                if otherCurrent == characterID {
                    map[otherKey] = "none"
                }
            }
        }
        map[key] = characterID
        UserDefaults.standard.set(map, forKey: toolCharacterMapKey)
    }

    public func linkedToolID(
        forCharacter characterID: String,
        allToolIDs: [String] = ["claude", "chatgpt", "antigravity"],
        specMapping: [String: String] = [:],
        fallback: String = "hachiware"
    ) -> String? {
        for rawTool in allToolIDs {
            let key = Self.canonicalToolKey(rawTool)
            let mapped = mappedCharacterID(forTool: key, specMapping: specMapping, fallback: fallback)
            if mapped == characterID {
                return key
            }
        }
        return nil
    }

    // MARK: - Desktop App Accessibility Watchers

    private func desktopWatcherKey(_ tool: String) -> String {
        tool == "chatgpt" ? chatGPTDesktopWatcherEnabledKey : "ChiikawaDesktop.DesktopWatcherEnabled.\(tool)"
    }

    public func isDesktopWatcherEnabled(tool: String) -> Bool {
        let key = desktopWatcherKey(tool)
        return UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
    }

    public func setDesktopWatcherEnabled(_ enabled: Bool, tool: String) {
        UserDefaults.standard.set(enabled, forKey: desktopWatcherKey(tool))
    }

    public var hasAskedAXForChatGPT: Bool {
        return UserDefaults.standard.bool(forKey: askedAXForChatGPTKey)
    }

    public func markAskedAXForChatGPT() {
        UserDefaults.standard.set(true, forKey: askedAXForChatGPTKey)
    }
}
