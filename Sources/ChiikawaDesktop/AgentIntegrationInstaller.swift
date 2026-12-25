import AppKit
import Foundation

/// Automatically detects and configures bundled AI tool integrations (Claude Code hooks,
/// Antigravity hooks, and ChatGPT browser extension folder) from inside ChiikawaDesktop.app.
public final class AgentIntegrationInstaller {
    public static let shared = AgentIntegrationInstaller()

    private let claudeOptOutKey = "ChiikawaDesktop.OptOutClaudeAutoConnect"
    private let antigravityOptOutKey = "ChiikawaDesktop.OptOutAntigravityAutoConnect"
    private let codexOptOutKey = "ChiikawaDesktop.OptOutCodexAutoConnect"

    private let claudeEvents = [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop",
        "StopFailure", "PreCompact", "PermissionRequest", "Notification"
    ]
    private let codexEvents = [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop"
    ]
    private let codexMatcherEvents: Set<String> = ["PreToolUse", "PostToolUse", "PermissionRequest"]
    private let claudeHookMarker = "claude-code/hook.py"
    private let codexHookMarker = "codex/hook.py"
    private let antigravityHookKey = "chiikawa-desktop"

    private init() {}

    public var integrationsRootURL: URL {
        let fm = FileManager.default
        if let bundleInt = Bundle.main.resourceURL?.appendingPathComponent("integrations"),
           fm.fileExists(atPath: bundleInt.path) {
            return bundleInt
        }
        return URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("integrations")
    }

    private var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
    }

    private var antigravityHooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/hooks.json")
    }

    private var codexHooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/hooks.json")
    }

    public func autoConfigureOnStartup() {
        let fm = FileManager.default
        if !UserDefaults.standard.bool(forKey: claudeOptOutKey) {
            let claudeDir = claudeSettingsURL.deletingLastPathComponent()
            if fm.fileExists(atPath: claudeDir.path) {
                installClaudeHooks()
            }
        }
        if !UserDefaults.standard.bool(forKey: antigravityOptOutKey) {
            let geminiConfigDir = antigravityHooksURL.deletingLastPathComponent()
            if fm.fileExists(atPath: geminiConfigDir.path) {
                installAntigravityHooks()
            }
        }
        if !UserDefaults.standard.bool(forKey: codexOptOutKey) {
            let codexDir = codexHooksURL.deletingLastPathComponent()
            if fm.fileExists(atPath: codexDir.path) {
                installCodexHooks()
            }
        }
    }

    // MARK: - Claude Code Hooks

    public func isClaudeHooksInstalled() -> Bool {
        return hasCommandHook(at: claudeSettingsURL, marker: claudeHookMarker)
    }

    public func toggleClaudeHooks() {
        if isClaudeHooksInstalled() {
            UserDefaults.standard.set(true, forKey: claudeOptOutKey)
            uninstallClaudeHooks()
        } else {
            UserDefaults.standard.set(false, forKey: claudeOptOutKey)
            installClaudeHooks()
        }
    }

    public func installClaudeHooks() {
        installCommandHooks(
            at: claudeSettingsURL,
            relativeScriptPath: "claude-code/hook.py",
            marker: claudeHookMarker,
            events: claudeEvents,
            matcherEvents: []
        )
    }

    public func uninstallClaudeHooks() {
        uninstallCommandHooks(at: claudeSettingsURL, marker: claudeHookMarker)
    }

    // MARK: - Codex / ChatGPT Desktop Hooks

    public func isCodexHooksInstalled() -> Bool {
        return hasCommandHook(at: codexHooksURL, marker: codexHookMarker)
    }

    public func toggleCodexHooks() {
        if isCodexHooksInstalled() {
            UserDefaults.standard.set(true, forKey: codexOptOutKey)
            uninstallCodexHooks()
        } else {
            UserDefaults.standard.set(false, forKey: codexOptOutKey)
            installCodexHooks()
        }
    }

    public func installCodexHooks() {
        installCommandHooks(
            at: codexHooksURL,
            relativeScriptPath: "codex/hook.py",
            marker: codexHookMarker,
            events: codexEvents,
            matcherEvents: codexMatcherEvents
        )
    }

    public func uninstallCodexHooks() {
        uninstallCommandHooks(at: codexHooksURL, marker: codexHookMarker)
    }

    // MARK: - Shared Command Hook Config Helpers

    private func hasCommandHook(at url: URL, marker: String) -> Bool {
        guard let root = loadJSONDict(at: url),
              let hooks = root["hooks"] as? [String: Any] else { return false }
        for (_, value) in hooks {
            guard let entries = value as? [[String: Any]] else { continue }
            for entry in entries {
                guard let sub = entry["hooks"] as? [[String: Any]] else { continue }
                if sub.contains(where: { ($0["command"] as? String)?.contains(marker) == true }) {
                    return true
                }
            }
        }
        return false
    }

    private func installCommandHooks(
        at configURL: URL,
        relativeScriptPath: String,
        marker: String,
        events: [String],
        matcherEvents: Set<String>
    ) {
        let hookScript = integrationsRootURL.appendingPathComponent(relativeScriptPath).path
        guard FileManager.default.fileExists(atPath: hookScript) else { return }

        if isUnreadable(configURL) { return }
        var root = loadJSONDict(at: configURL) ?? [:]
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        stripCommandHooks(from: &hooks, marker: marker)

        let py = resolvePython3()
        for event in events {
            let cmd = "\"\(py)\" \"\(hookScript)\" \(event)"
            var newEntry: [String: Any] = [
                "hooks": [["type": "command", "command": cmd]]
            ]
            if matcherEvents.contains(event) {
                newEntry["matcher"] = ""
            }
            var entries = (hooks[event] as? [[String: Any]]) ?? []
            entries.append(newEntry)
            hooks[event] = entries
        }

        root["hooks"] = hooks
        saveJSONDict(root, to: configURL)
    }

    private func uninstallCommandHooks(at configURL: URL, marker: String) {
        guard var root = loadJSONDict(at: configURL),
              var hooks = root["hooks"] as? [String: Any] else { return }
        stripCommandHooks(from: &hooks, marker: marker)
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }
        saveJSONDict(root, to: configURL)
    }

    private func stripCommandHooks(from hooks: inout [String: Any], marker: String) {
        for key in Array(hooks.keys) {
            guard let entries = hooks[key] as? [[String: Any]] else { continue }
            let kept = entries.filter { entry in
                guard let sub = entry["hooks"] as? [[String: Any]] else { return true }
                return !sub.contains(where: { ($0["command"] as? String)?.contains(marker) == true })
            }
            if kept.isEmpty {
                hooks.removeValue(forKey: key)
            } else {
                hooks[key] = kept
            }
        }
    }

    // MARK: - Antigravity Hooks

    public func isAntigravityHooksInstalled() -> Bool {
        guard let root = loadJSONDict(at: antigravityHooksURL) else { return false }
        return root[antigravityHookKey] != nil
    }

    public func toggleAntigravityHooks() {
        if isAntigravityHooksInstalled() {
            UserDefaults.standard.set(true, forKey: antigravityOptOutKey)
            uninstallAntigravityHooks()
        } else {
            UserDefaults.standard.set(false, forKey: antigravityOptOutKey)
            installAntigravityHooks()
        }
    }

    public func installAntigravityHooks() {
        let hookScript = integrationsRootURL.appendingPathComponent("antigravity/hook.py").path
        guard FileManager.default.fileExists(atPath: hookScript) else { return }

        if isUnreadable(antigravityHooksURL) { return }
        var root = loadJSONDict(at: antigravityHooksURL) ?? [:]
        let py = resolvePython3()
        root[antigravityHookKey] = [
            "enabled": true,
            "SessionStart": [["type": "command", "command": "\"\(py)\" \"\(hookScript)\" SessionStart", "timeout": 5]],
            "PreInvocation": [["type": "command", "command": "\"\(py)\" \"\(hookScript)\" PreInvocation", "timeout": 5]],
            "PreToolUse": [[
                "matcher": "ask_question",
                "hooks": [["type": "command", "command": "\"\(py)\" \"\(hookScript)\" PreToolUse", "timeout": 5]]
            ]],
            "PostToolUse": [[
                "matcher": "ask_question",
                "hooks": [["type": "command", "command": "\"\(py)\" \"\(hookScript)\" PostToolUse", "timeout": 5]]
            ]],
            "Stop": [["type": "command", "command": "\"\(py)\" \"\(hookScript)\" Stop", "timeout": 5]]
        ]
        saveJSONDict(root, to: antigravityHooksURL)
    }

    public func uninstallAntigravityHooks() {
        guard var root = loadJSONDict(at: antigravityHooksURL) else { return }
        root.removeValue(forKey: antigravityHookKey)
        saveJSONDict(root, to: antigravityHooksURL)
    }

    // MARK: - ChatGPT Extension Folder

    public func openChatGPTExtensionFolder() {
        let folder = integrationsRootURL.appendingPathComponent("chatgpt-extension")
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.open(folder)
        }
    }

    // MARK: - Helpers

    private func resolvePython3() -> String {
        let candidates = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            return c
        }
        return "python3"
    }

    /// True when the user's file has content we cannot parse (a typo, comments, or a file
    /// another program is writing). Installing hooks then would replace every setting in it.
    private func isUnreadable(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        if let text = try? String(contentsOf: url, encoding: .utf8),
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if loadJSONDict(at: url) != nil { return false }
        NSLog("ChiikawaDesktop: not connected, %@ is not valid JSON and was left unchanged", url.path)
        return true
    }

    private func loadJSONDict(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private func saveJSONDict(_ dict: [String: Any], to url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
