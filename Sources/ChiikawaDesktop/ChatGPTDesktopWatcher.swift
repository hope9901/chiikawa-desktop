import AppKit
import ApplicationServices
import Foundation

/// Low-resource macOS Accessibility (`AXUIElement`) watcher for `ChatGPT.app`
/// (`com.openai.codex` / `com.openai.chat`). Detects active text and image generation
/// in ChatGPT Desktop (where OpenAI does not emit Codex lifecycle hooks) and forwards
/// `"working"` / `"complete"` events to the mapped desktop character.
public final class ChatGPTDesktopWatcher {
    public static let shared = ChatGPTDesktopWatcher()

    private let targetBundleIDs: Set<String> = ["com.openai.codex", "com.openai.chat"]
    private let skippedRoles: Set<String> = ["AXMenuBar", "AXMenu", "AXMenuItem", "AXToolbar"]
    private let progressRoles: Set<String> = ["AXStaticText", "AXGroup", "AXProgressIndicator", "AXBusyIndicator"]

    private let buttonContainsKeywords: [String] = [
        "stop-button",
        "stop_button",
        "stop generating",
        "stop streaming",
        "stop response",
        "cancel generation",
        "생성 중지",
        "스트리밍 중지",
        "응답 중지",
        "생성 취소",
        "이미지 생성 중지"
    ]
    private let exactButtonLabels: Set<String> = ["stop", "중지"]

    private let progressPrefixes: [String] = [
        "creating image",
        "generating image",
        "getting started",
        "이미지 생성 중",
        "이미지를 생성하는 중",
        "이미지를 만드는 중",
        "이미지 만드는 중"
    ]

    private let workerQueue = DispatchQueue(label: "com.chiikawa.chatgpt-ax-watcher", qos: .utility)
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
    private let maxNodesPerPoll: Int = 260
    private let maxDepthPerPoll: Int = 16
    private let maxWindowsPerPoll: Int = 2
    private let messagingTimeoutSeconds: Float = 0.25

    private init() {}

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
        let enabled = UserPreferencesStore.shared.isChatGPTDesktopWatcherEnabled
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
                return self.targetBundleIDs.contains(bid)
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
            // Electron apps (such as ChatGPT Desktop / com.openai.codex) lazily expose AXWebArea only when enabled.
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
            if visited >= maxNodesPerPoll {
                break
            }
        }
        return false
    }

    private func searchSubtree(_ element: AXUIElement, depth: Int, visited: inout Int) -> Bool {
        if visited >= maxNodesPerPoll || depth > maxDepthPerPoll {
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
            if visited >= maxNodesPerPoll {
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
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower.isEmpty { continue }
            if exactButtonLabels.contains(lower) {
                return true
            }
            if buttonContainsKeywords.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        return false
    }

    private func isGenerationProgressElement(_ element: AXUIElement) -> Bool {
        let attrs = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
        for attr in attrs {
            guard let raw = copyStringAttribute(element, attr) else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.count > 48 { continue }
            let lower = trimmed.lowercased()
            if progressPrefixes.contains(where: { lower == $0 || lower.hasPrefix($0) }) {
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
}
