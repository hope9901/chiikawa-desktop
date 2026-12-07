import AppKit
import Foundation

/// Automatically detects and configures bundled AI tool integrations (Claude Code hooks,
/// Antigravity hooks, and ChatGPT browser extension folder) from inside ChiikawaDesktop.app.
public final class AgentIntegrationInstaller {
    public static let shared = AgentIntegrationInstaller()

    private let claudeOptOutKey = "ChiikawaDesktop.OptOutClaudeAutoConnect"
    private let antigravityOptOutKey = "ChiikawaDesktop.OptOutAntigravityAutoConnect"

    private let claudeEvents = [
        "UserPromptSubmit", "PreToolUse", "Stop",
        "StopFailure", "PreCompact", "PermissionRequest", "Notification"
    ]
    private let claudeHookMarker = "claude-code/hook.py"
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
    }

    // MARK: - Claude Code Hooks

    public func isClaudeHooksInstalled() -> Bool {
        guard let root = loadJSONDict(at: claudeSettingsURL),
              let hooks = root["hooks"] as? [String: Any] else { return false }
        for (_, value) in hooks {
            guard let entries = value as? [[String: Any]] else { continue }
            for entry in entries {
                guard let sub = entry["hooks"] as? [[String: Any]] else { continue }
                if sub.contains(where: { ($0["command"] as? String)?.contains(claudeHookMarker) == true }) {
                    return true
                }
            }
        }
        return false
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
        let hookScript = integrationsRootURL.appendingPathComponent("claude-code/hook.py").path
        guard FileManager.default.fileExists(atPath: hookScript) else { return }

        var root = loadJSONDict(at: claudeSettingsURL) ?? [:]
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        stripClaudeChiikawaHooks(&hooks)

        let py = resolvePython3()
        for event in claudeEvents {
            let cmd = "\"\(py)\" \"\(hookScript)\" \(event)"
            let newEntry: [String: Any] = [
                "hooks": [["type": "command", "command": cmd]]
            ]
            var entries = (hooks[event] as? [[String: Any]]) ?? []
            entries.append(newEntry)
            hooks[event] = entries
        }

        root["hooks"] = hooks
        saveJSONDict(root, to: claudeSettingsURL)
    }

    public func uninstallClaudeHooks() {
        guard var root = loadJSONDict(at: claudeSettingsURL),
              var hooks = root["hooks"] as? [String: Any] else { return }
        stripClaudeChiikawaHooks(&hooks)
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }
        saveJSONDict(root, to: claudeSettingsURL)
    }

    private func stripClaudeChiikawaHooks(_ hooks: inout [String: Any]) {
        for key in Array(hooks.keys) {
            guard let entries = hooks[key] as? [[String: Any]] else { continue }
            let kept = entries.filter { entry in
                guard let sub = entry["hooks"] as? [[String: Any]] else { return true }
                return !sub.contains(where: { ($0["command"] as? String)?.contains(claudeHookMarker) == true })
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

        var root = loadJSONDict(at: antigravityHooksURL) ?? [:]
        let py = resolvePython3()
        root[antigravityHookKey] = [
            "enabled": true,
            "SessionStart": [["type": "command", "command": "\"\(py)\" \"\(hookScript)\" SessionStart", "timeout": 5]],
            "PreInvocation": [["type": "command", "command": "\"\(py)\" \"\(hookScript)\" PreInvocation", "timeout": 5]],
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
