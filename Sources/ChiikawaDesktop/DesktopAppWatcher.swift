import AppKit
import ApplicationServices
import Foundation

/// Low-resource macOS Accessibility (`AXUIElement`) watcher for AI desktop apps. Detects
/// that the app is answering from what is on screen (a Stop button, a "working" label) and
/// forwards `"working"` / `"complete"` events to the mapped desktop character.
///
/// Needed where no lifecycle hook can reach this Mac:
/// - ChatGPT.app chats and image generation (no Codex hooks)
/// - Claude.app cloud sessions, which run on Anthropic's servers and cannot call
///   127.0.0.1 here, and ordinary Claude chats, which have no hooks
public final class DesktopAppWatcher {
    /// What "answering" looks like in one app. All text is lowercase.
    public struct Signals {
        var bundleIDs: Set<String>
        var exactButtonLabels: Set<String>
        var buttonContains: [String]
        var progressPrefixes: [String] = []
        /// Accessible names such as "Fix the bug, Claude is working" in a session list.
        var workingSuffixes: [String] = []
        var maxNodesPerPoll = 260
        var maxDepthPerPoll = 16
    }

    public static let chatGPT = DesktopAppWatcher(tool: "chatgpt", signals: Signals(
        bundleIDs: ["com.openai.codex", "com.openai.chat"],
        exactButtonLabels: ["stop", "중지"],
        buttonContains: [
            "stop-button", "stop_button", "stop generating", "stop streaming", "stop response",
            "cancel generation", "생성 중지", "스트리밍 중지", "응답 중지", "생성 취소", "이미지 생성 중지"
        ],
        progressPrefixes: [
            "creating image", "generating image", "getting started",
            "이미지 생성 중", "이미지를 생성하는 중", "이미지를 만드는 중", "이미지 만드는 중"
        ]
    ))

    public static let claude = DesktopAppWatcher(tool: "claude", signals: Signals(
        bundleIDs: ["com.anthropic.claudefordesktop"],
        exactButtonLabels: ["stop", "interrupt", "중지", "중단"],
        buttonContains: ["stop response", "stop generating", "stop claude", "응답 중지", "응답 중단", "생성 중지"],
        workingSuffixes: [", claude is working", ", claude가 작업 중입니다"],
        // The composer sits deeper than in ChatGPT, below a long transcript and session list.
        maxNodesPerPoll: 1200,
        maxDepthPerPoll: 40
    ))

    public static let all = [chatGPT, claude]

    public let tool: String
    private let signals: Signals
    private let skippedRoles: Set<String> = ["AXMenuBar", "AXMenu", "AXMenuItem", "AXToolbar"]
    private let progressRoles: Set<String> = ["AXStaticText", "AXGroup", "AXProgressIndicator", "AXBusyIndicator"]

    private let workerQueue = DispatchQueue(label: "com.chiikawa.ax-watcher", qos: .utility)
    private let stateLock = NSLock()
    private var timer: DispatchSourceTimer?

    private var shouldWatchProvider: (() -> Bool)?
    private var onStateEvent: ((String) -> Void)?

    // Guarded by workerQueue (mirrored into snapshot fields under stateLock)
    private var isPaused: Bool = false
    private var isPollingInFlight: Bool = false
    private var enabledAXPids: Set<pid_t> = []
    private var isGenerating: Bool = false
    private var missCount: Int = 0
    private var lastHeartbeatAt: TimeInterval = 0

    // Snapshot fields guarded by stateLock
    private var snapshotTargetRunning: Bool = false
    private var snapshotGenerating: Bool = false

    private let pollIntervalSeconds: TimeInterval = 1.2
    private let heartbeatSeconds: TimeInterval = 30.0
    private let completeDebounceMisses: Int = 2
    private let maxWindowsPerPoll: Int = 2
    private let messagingTimeoutSeconds: Float = 0.25

    init(tool: String, signals: Signals) {
        self.tool = tool
        self.signals = signals
    }

    @discardableResult
    public func requestAccessibilityPermissionIfNeeded(promptUser: Bool) -> Bool {
        if AXIsProcessTrusted() {
            return true
        }
        guard promptUser else { return false }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func start(
        shouldWatch: @escaping () -> Bool,
        onStateEvent: @escaping (String) -> Void
    ) {
        workerQueue.async { [weak self] in
            guard let self else { return }
            self.shouldWatchProvider = shouldWatch
            self.onStateEvent = onStateEvent
            self.timer?.cancel()

            let t = DispatchSource.makeTimerSource(queue: self.workerQueue)
            t.schedule(deadline: .now() + 1.0, repeating: self.pollIntervalSeconds, leeway: .milliseconds(300))
            t.setEventHandler { [weak self] in
                self?.schedulePoll()
            }
            self.timer = t
            t.resume()
        }
    }

    public func stop() {
        workerQueue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.timer = nil
            self.isPollingInFlight = false
            self.enabledAXPids.removeAll()
            self.isGenerating = false
            self.missCount = 0
            self.updateSnapshot(targetRunning: false, generating: false)
        }
    }

    public func setPaused(_ paused: Bool) {
        workerQueue.async { [weak self] in
            self?.isPaused = paused
        }
    }

    public func statusSnapshot() -> [String: Any] {
        let enabled = UserPreferencesStore.shared.isDesktopWatcherEnabled(tool: tool)
        let trusted = AXIsProcessTrusted()
        stateLock.lock()
        let running = snapshotTargetRunning
        let generating = snapshotGenerating
        stateLock.unlock()
        return [
            "enabled": enabled,
            "accessibilityTrusted": trusted,
            "targetRunning": running,
            "generating": generating
        ]
    }

    private func updateSnapshot(targetRunning: Bool, generating: Bool) {
        stateLock.lock()
        snapshotTargetRunning = targetRunning
        snapshotGenerating = generating
        stateLock.unlock()
    }

    private func schedulePoll() {
        guard !isPaused, !isPollingInFlight else { return }
        guard AXIsProcessTrusted() else {
            if isGenerating {
                isGenerating = false
                missCount = 0
            }
            updateSnapshot(targetRunning: false, generating: false)
            return
        }

        guard let shouldWatch = shouldWatchProvider else { return }
        isPollingInFlight = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard shouldWatch() else {
                self.workerQueue.async {
                    self.resetWhenIdle(targetRunning: false)
                    self.isPollingInFlight = false
                }
                return
            }

            let matchedApps = NSWorkspace.shared.runningApplications.filter { app in
                guard app.activationPolicy == .regular, !app.isHidden else { return false }
                guard let bid = app.bundleIdentifier?.lowercased() else { return false }
                return self.signals.bundleIDs.contains(bid)
            }
            let pids = matchedApps.map(\.processIdentifier)

            self.workerQueue.async {
                self.inspect(pids: pids)
                self.isPollingInFlight = false
            }
        }
    }

    private func resetWhenIdle(targetRunning: Bool) {
        if isGenerating {
            isGenerating = false
            missCount = 0
        }
        updateSnapshot(targetRunning: targetRunning, generating: false)
    }

    private func inspect(pids: [pid_t]) {
        let activePidSet = Set(pids)
        enabledAXPids = enabledAXPids.intersection(activePidSet)

        guard !pids.isEmpty else {
            resetWhenIdle(targetRunning: false)
            return
        }

        var detected = false
        for pid in pids {
            if isTargetGenerating(pid: pid) {
                detected = true
                break
            }
        }

        let now = Date.timeIntervalSinceReferenceDate
        if detected {
            missCount = 0
            if !isGenerating || (now - lastHeartbeatAt) >= heartbeatSeconds {
                isGenerating = true
                lastHeartbeatAt = now
                emitState("working")
            }
        } else if isGenerating {
            missCount += 1
            if missCount >= completeDebounceMisses {
                isGenerating = false
                missCount = 0
                emitState("complete")
            }
        }

        updateSnapshot(targetRunning: true, generating: isGenerating)
    }

    private func emitState(_ state: String) {
        guard let handler = onStateEvent else { return }
        DispatchQueue.main.async {
            handler(state)
        }
    }

    private func isTargetGenerating(pid: pid_t) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, messagingTimeoutSeconds)

        if !enabledAXPids.contains(pid) {
            // Electron apps (ChatGPT, Claude) lazily expose AXWebArea only when enabled.
            _ = AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            enabledAXPids.insert(pid)
        }

        var winsRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef)
        guard err == .success, let wins = winsRef as? [AXUIElement], !wins.isEmpty else {
            return false
        }

        var visited = 0
        for window in wins.prefix(maxWindowsPerPoll) {
            if searchSubtree(window, depth: 0, visited: &visited) {
                return true
            }
            if visited >= signals.maxNodesPerPoll {
                break
            }
        }
        return false
    }

    private func searchSubtree(_ element: AXUIElement, depth: Int, visited: inout Int) -> Bool {
        if visited >= signals.maxNodesPerPoll || depth > signals.maxDepthPerPoll {
            return false
        }
        visited += 1

        let role = copyStringAttribute(element, kAXRoleAttribute) ?? ""
        if skippedRoles.contains(role) {
            return false
        }

        if role == "AXButton" && isStopButton(element) {
            return true
        }

        if progressRoles.contains(role) && isGenerationProgressElement(element) {
            return true
        }

        if !signals.workingSuffixes.isEmpty && isWorkingItem(element) {
            return true
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement], !children.isEmpty else {
            return false
        }

        // Traverse in reverse order so the bottom composer (Stop button) and latest message are visited first.
        for child in children.reversed() {
            if searchSubtree(child, depth: depth + 1, visited: &visited) {
                return true
            }
            if visited >= signals.maxNodesPerPoll {
                break
            }
        }
        return false
    }

    private func isStopButton(_ element: AXUIElement) -> Bool {
        let attrs = [
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXHelpAttribute,
            "AXIdentifier",
            "AXDOMIdentifier"
        ]
        for attr in attrs {
            guard let raw = copyStringAttribute(element, attr) else { continue }
            if matchesStopLabel(raw) {
                return true
            }
        }
        return false
    }

    func matchesStopLabel(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return signals.exactButtonLabels.contains(lower)
            || signals.buttonContains.contains(where: { lower.contains($0) })
    }

    private func isWorkingItem(_ element: AXUIElement) -> Bool {
        [kAXDescriptionAttribute, kAXTitleAttribute].contains { attr in
            copyStringAttribute(element, attr).map(matchesWorkingLabel) ?? false
        }
    }

    func matchesWorkingLabel(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return signals.workingSuffixes.contains(where: { lower.hasSuffix($0) })
    }

    private func isGenerationProgressElement(_ element: AXUIElement) -> Bool {
        guard !signals.progressPrefixes.isEmpty else { return false }
        let attrs = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
        for attr in attrs {
            guard let raw = copyStringAttribute(element, attr) else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.count > 48 { continue }
            let lower = trimmed.lowercased()
            if signals.progressPrefixes.contains(where: { lower == $0 || lower.hasPrefix($0) }) {
                return true
            }
        }
        return false
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else {
            return nil
        }
        return ref as? String
    }

    // MARK: - Diagnostics

    /// Names of the buttons and links the app shows right now, for when detection misses.
    /// Written to a local file only: they can include session titles.
    public func writeDiagnostics(to url: URL, completion: @escaping (Bool) -> Void) {
        workerQueue.async { [self] in
            var lines = ["\(tool): accessibility allowed = \(AXIsProcessTrusted())"]
            let apps = NSWorkspace.shared.runningApplications.filter {
                signals.bundleIDs.contains($0.bundleIdentifier?.lowercased() ?? "")
            }
            lines.append("running = \(!apps.isEmpty)")
            for app in apps {
                let axApp = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(axApp, 1.0)
                _ = AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                var ref: CFTypeRef?
                AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref)
                var visited = 0
                for window in (ref as? [AXUIElement]) ?? [] {
                    collectNames(window, depth: 0, visited: &visited, into: &lines)
                }
                lines.append("elements = \(visited)")
            }
            let ok = (try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)) != nil
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private func collectNames(_ element: AXUIElement, depth: Int, visited: inout Int, into lines: inout [String]) {
        guard visited < 6000, depth < 80 else { return }
        visited += 1
        let role = copyStringAttribute(element, kAXRoleAttribute) ?? ""
        if role == "AXButton" || role == "AXLink" || role == "AXPopUpButton" {
            let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXDOMIdentifier"]
                .compactMap { copyStringAttribute(element, $0) }.filter { !$0.isEmpty }
            lines.append("depth \(depth) #\(visited) \(role) \(names)")
        }
        var ref: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref)
        for child in ((ref as? [AXUIElement]) ?? []).reversed() {
            collectNames(child, depth: depth + 1, visited: &visited, into: &lines)
        }
    }
}
