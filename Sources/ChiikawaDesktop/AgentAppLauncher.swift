import AppKit

/// Opens or brings to front the desktop app / terminal prompt / web URL associated
/// with a linked AI tool when the user single-clicks that tool's mapped character.
public enum AgentAppLauncher {
    public static func openApp(forTool rawTool: String) {
        let tool = UserPreferencesStore.canonicalToolKey(rawTool)
        switch tool {
        case "chatgpt":
            openChatGPT()
        case "antigravity":
            openAntigravity()
        case "claude":
            openClaudeCode()
        default:
            break
        }
    }

    private static func activateRunningApp(matching predicates: [String]) -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        for token in predicates {
            let needle = token.lowercased()
            if let app = apps.first(where: {
                ($0.localizedName?.lowercased().contains(needle) ?? false) ||
                ($0.bundleIdentifier?.lowercased().contains(needle) ?? false)
            }) {
                app.unhide()
                app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                return true
            }
        }
        return false
    }

    private static func openInstalledApp(atPaths paths: [String]) -> Bool {
        let fm = FileManager.default
        for path in paths where fm.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
            return true
        }
        return false
    }

    private static func openChatGPT() {
        if activateRunningApp(matching: ["com.openai.chat", "chatgpt"]) { return }
        if openInstalledApp(atPaths: [
            "/Applications/ChatGPT.app",
            "\(NSHomeDirectory())/Applications/ChatGPT.app"
        ]) { return }
        if let url = URL(string: "https://chatgpt.com") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func openAntigravity() {
        if activateRunningApp(matching: ["antigravity"]) { return }
        if openInstalledApp(atPaths: [
            "/Applications/Antigravity.app",
            "\(NSHomeDirectory())/Applications/Antigravity.app"
        ]) { return }
        if let url = URL(string: "https://gemini.google.com") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func openClaudeCode() {
        // Prefer bringing an already-running terminal/IDE (where Claude Code runs) to front
        if activateRunningApp(matching: [
            "com.googlecode.iterm2",
            "dev.warp.warp-stable",
            "com.mitchellh.ghostty",
            "com.github.wez.wezterm",
            "com.apple.terminal",
            "com.todesktop.230313mzl4w4u92", // Cursor
            "com.microsoft.vscode",
            "com.anthropic.claudefordesktop"
        ]) {
            return
        }

        // Otherwise open Terminal with a fresh `claude` prompt
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = [
            "-e", "tell application \"Terminal\" to do script \"claude\"",
            "-e", "tell application \"Terminal\" to activate"
        ]
        try? proc.run()
    }
}
