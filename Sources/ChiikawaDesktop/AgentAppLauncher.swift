import AppKit

/// Opens, reopens (even if all windows were closed), or brings to front the desktop app /
/// terminal prompt / web URL associated with a linked AI tool when the user clicks its character.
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

    /// Uses NSWorkspace.openApplication (the same reopen action as clicking a Dock icon),
    /// which launches the app if quit, opens a new window if all windows were closed,
    /// or brings existing windows to the front if already open.
    @discardableResult
    private static func launchOrReopenApp(bundleIDs: [String], fallbackPaths: [String]) -> Bool {
        let ws = NSWorkspace.shared
        let fm = FileManager.default

        var targetURL: URL?
        for bid in bundleIDs {
            if let url = ws.urlForApplication(withBundleIdentifier: bid) {
                targetURL = url
                break
            }
        }
        if targetURL == nil {
            for path in fallbackPaths where fm.fileExists(atPath: path) {
                targetURL = URL(fileURLWithPath: path)
                break
            }
        }
        if targetURL == nil {
            for bid in bundleIDs {
                if let running = ws.runningApplications.first(where: {
                    $0.activationPolicy == .regular &&
                    ($0.bundleIdentifier?.lowercased() == bid.lowercased())
                }), let url = running.bundleURL {
                    targetURL = url
                    break
                }
            }
        }

        guard let appURL = targetURL else { return false }

        // If already running as a regular GUI app, unhide first then call openApplication so closed windows reopen
        if let running = ws.runningApplications.first(where: {
            $0.activationPolicy == .regular && $0.bundleURL == appURL
        }) {
            running.unhide()
        }

        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.hidesOthers = false
        ws.openApplication(at: appURL, configuration: cfg) { app, _ in
            if let app {
                DispatchQueue.main.async {
                    app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                }
            }
        }
        return true
    }

    private static func openChatGPT() {
        if launchOrReopenApp(
            bundleIDs: ["com.openai.codex", "com.openai.chat"],
            fallbackPaths: [
                "/Applications/ChatGPT.app",
                "\(NSHomeDirectory())/Applications/ChatGPT.app"
            ]
        ) {
            return
        }
        if let url = URL(string: "https://chatgpt.com") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func openAntigravity() {
        if launchOrReopenApp(
            bundleIDs: ["com.google.antigravity"],
            fallbackPaths: [
                "/Applications/Antigravity.app",
                "\(NSHomeDirectory())/Applications/Antigravity.app"
            ]
        ) {
            return
        }
        if let url = URL(string: "https://gemini.google.com") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func openClaudeCode() {
        // 1. The Claude desktop app always wins when it is installed. A terminal that merely
        //    happens to be running says nothing about Claude, so it must not be checked first.
        if launchOrReopenApp(
            bundleIDs: ["com.anthropic.claudefordesktop"],
            fallbackPaths: [
                "/Applications/Claude.app",
                "\(NSHomeDirectory())/Applications/Claude.app"
            ]
        ) {
            return
        }

        // 2. No Claude app (CLI-only Mac): focus the terminal / IDE that is already running
        let ws = NSWorkspace.shared
        let cliHostBundleIDs = [
            "com.googlecode.iterm2",
            "dev.warp.warp-stable",
            "com.mitchellh.ghostty",
            "com.github.wez.wezterm",
            "com.apple.Terminal",
            "com.todesktop.230313mzl4w4u92", // Cursor
            "com.microsoft.VSCode"
        ]
        for bid in cliHostBundleIDs {
            if let running = ws.runningApplications.first(where: {
                $0.activationPolicy == .regular &&
                ($0.bundleIdentifier?.caseInsensitiveCompare(bid) == .orderedSame)
            }), let appURL = running.bundleURL {
                running.unhide()
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                ws.openApplication(at: appURL, configuration: cfg, completionHandler: nil)
                return
            }
        }

        // 3. Otherwise open Terminal with a fresh `claude` prompt
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = [
            "-e", "tell application \"Terminal\" to do script \"claude\"",
            "-e", "tell application \"Terminal\" to activate"
        ]
        try? proc.run()
    }
}
