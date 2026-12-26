import AppKit
import CoreGraphics

public protocol OverlayViewDelegate: AnyObject {
    func overlayViewRequestToggleCharacter(characterID: String)
    func overlayViewRequestToggleDefaultStartupCharacter(characterID: String)
    func overlayViewRequestSetDefaultStartupScale(_ scale: Double)
    func overlayViewRequestToggleWandering()
    func overlayViewRequestToggleSongFeature()
    func overlayViewRequestToggleLaunchAtLogin()
    func overlayViewRequestSetScale(_ scale: Double)
    func overlayViewDidChangeActiveCharacters()
    func overlayViewRequestQuit()
}

public final class OverlayView: NSView {
    public weak var delegate: OverlayViewDelegate?

    private let specBundle: SpecBundle
    private let windowTracker: WindowTracker
    private let physicsWorld: PhysicsWorld
    private let spriteRepository: SpriteAssetRepository

    public private(set) var characters: [CharacterEntity] = []
    public var wanderingEnabled: Bool = true
    public var currentScale: Double = 1.0
    public private(set) var isAgentConnected: Bool = false
    private var songFeatureUserOverride: Bool? = nil

    public var isSongFeatureEnabled: Bool {
        if let override = songFeatureUserOverride {
            return override
        }
        let cfg = specBundle.characterFSM.agentIntegration
        if isAgentConnected {
            return cfg?.songEnabledWhenAgentConnected ?? false
        }
        return cfg?.songEnabledByDefault ?? true
    }

    private var grabbedCharacter: CharacterEntity?
    private weak var rightClickedCharacter: CharacterEntity?
    private var lastUpdateTimestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastVisualFingerprints: [UUID: Int] = [:]

    /// Companion views on secondary monitors that mirror and render the same shared characters in their own screen space.
    public var mirrorViews: [MonitorMirrorView] = []

    public init(frame: NSRect, specBundle: SpecBundle, windowTracker: WindowTracker, physicsWorld: PhysicsWorld) {
        self.specBundle = specBundle
        self.windowTracker = windowTracker
        self.physicsWorld = physicsWorld
        self.spriteRepository = SpriteAssetRepository(fsmSpec: specBundle.characterFSM)
        super.init(frame: frame)
        self.wantsLayer = true
        self.layer?.isOpaque = false
        self.layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }

    ///Offset of this primary view's window in virtual-desktop coordinates (`WindowTracker.virtualDesktopFrame.origin`).
    public var virtualOffset: CGPoint {
        guard let win = self.window else { return .zero }
        let union = WindowTracker.virtualDesktopFrame
        return CGPoint(x: win.frame.minX - union.minX, y: win.frame.minY - union.minY)
    }

    public func toVirtualPoint(_ localPt: CGPoint) -> CGPoint {
        let off = virtualOffset
        return CGPoint(x: localPt.x + off.x, y: localPt.y + off.y)
    }

    public func fromVirtualRect(_ virtualRect: CGRect) -> CGRect {
        let off = virtualOffset
        return virtualRect.offsetBy(dx: -off.x, dy: -off.y)
    }

    private func invalidateVirtualRect(_ virtualRect: CGRect) {
        let localRect = fromVirtualRect(virtualRect)
        if self.bounds.intersects(localRect) {
            self.setNeedsDisplay(localRect)
        }
        for mirror in mirrorViews {
            mirror.invalidateVirtualRect(virtualRect)
        }
    }

    // MARK: - Character Management (Unique per character ID, Max 4 enforced by spec)

    public func isCharacterActive(id: String) -> Bool {
        return characters.contains { $0.profile.id == id }
    }

    @discardableResult
    public func spawnCharacter(id: String) -> Bool {
        let limits = specBundle.physicsAndWorld.populationLimits
        guard characters.count < limits.maxConcurrentCharacters else { return false }

        if !limits.allowDuplicateCharacters && isCharacterActive(id: id) {
            return false
        }

        guard let profile = specBundle.characterFSM.defaultCharacters.first(where: { $0.id == id }) else {
            return false
        }

        let mouseScreenLoc = NSEvent.mouseLocation
        let virtualMouseX = Double(mouseScreenLoc.x - WindowTracker.virtualDesktopFrame.minX)
        let activeBounds = physicsWorld.usableMonitorBounds(atX: virtualMouseX)
        let margin = 120.0
        let minSpawnX = Double(activeBounds.minX) + margin
        let maxSpawnX = max(minSpawnX + 10.0, Double(activeBounds.maxX) - margin)
        let randomX = Double.random(in: minSpawnX...maxSpawnX)
        let spawnY = Double(activeBounds.maxY) - 140.0

        let entity = CharacterEntity(
            profile: profile,
            fsmSpec: specBundle.characterFSM,
            physics: physicsWorld,
            startX: randomX,
            startY: spawnY,
            scaleFactor: currentScale
        )
        entity.songFeatureEnabled = isSongFeatureEnabled
        characters.append(entity)
        invalidateVirtualRect(entity.dirtyRect)
        return true
    }

    public func removeCharacter(id: String) {
        AudioAssetPlayer.shared.stopSong(for: id)
        let targets = characters.filter { $0.profile.id == id }
        for target in targets {
            let oldRect = target.dirtyRect
            characters.removeAll { $0.instanceID == target.instanceID }
            invalidateVirtualRect(oldRect)
        }
    }

    /// Toggles a character by ID: if active on desktop -> rests (removes); if resting -> summons (spawns).
    public func toggleCharacter(id: String) {
        if isCharacterActive(id: id) {
            removeCharacter(id: id)
        } else {
            _ = spawnCharacter(id: id)
        }
    }

    public func setScaleForAll(_ scale: Double) {
        currentScale = scale
        for char in characters {
            let oldRect = char.dirtyRect
            char.scaleFactor = scale
            invalidateVirtualRect(oldRect.union(char.dirtyRect))
        }
    }

    // MARK: - Song Feature & AI Agent Integration

    public func toggleSongFeatureByUser() {
        songFeatureUserOverride = !isSongFeatureEnabled
        applySongFeatureStateToCharacters()
    }

    public func markAgentConnected() {
        let wasConnected = isAgentConnected
        isAgentConnected = true
        if !wasConnected {
            applySongFeatureStateToCharacters()
            delegate?.overlayViewDidChangeActiveCharacters()
        }
    }

    private func applySongFeatureStateToCharacters() {
        let enabled = isSongFeatureEnabled
        for char in characters {
            let oldRect = char.dirtyRect
            char.songFeatureEnabled = enabled
            if !enabled {
                char.stopSongAndMotion()
            }
            lastVisualFingerprints.removeValue(forKey: char.instanceID)
            invalidateVirtualRect(oldRect.union(char.dirtyRect))
        }
    }

    // MARK: - AI Agent Integration Event Handling

    public func resolveCharacterID(forTool tool: String?, explicitCharacter: String?) -> String? {
        if let explicit = explicitCharacter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           specBundle.characterFSM.defaultCharacters.contains(where: { $0.id == explicit }) {
            return explicit
        }
        let mapping = specBundle.characterFSM.agentIntegration?.toolCharacterMapping ?? [:]
        let normalizedTool = (tool ?? "default").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fallback = specBundle.characterFSM.defaultCharacters.first?.id ?? "hachiware"
        let selected = UserPreferencesStore.shared.mappedCharacterID(
            forTool: normalizedTool,
            specMapping: mapping,
            fallback: fallback
        )
        if selected == "none" {
            return nil
        }
        if specBundle.characterFSM.defaultCharacters.contains(where: { $0.id == selected }) {
            return selected
        }
        return fallback
    }

    /// Claude Code on this Mac reports through hooks, which know more than the screen does
    /// (for example that it is waiting for approval). While they are talking, the Claude
    /// window watcher stays quiet; it is there for cloud sessions and chats.
    public func noteHookEvent(tool: String?, state: String) {
        guard UserPreferencesStore.canonicalToolKey(tool ?? "") == "claude" else { return }
        let waiting = ["wait", "waiting", "permission", "input", "work_wait"].contains(state.lowercased())
        claudeHooksLeadUntil = Date().addingTimeInterval(waiting ? 1800 : 120)
    }

    public func handleWatcherEvent(tool: String, state: String) {
        if tool == "claude" && Date() < claudeHooksLeadUntil { return }
        _ = handleAgentEvent(tool: tool, state: state, message: nil, explicitCharacter: nil)
    }

    public func handleAgentEvent(tool: String?, state: String, message: String?, explicitCharacter: String?) -> [String: Any] {
        markAgentConnected()
        let normalizedState = state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedState == "connect" || normalizedState == "connected" || normalizedState == "ping" {
            return [
                "ok": true,
                "agentConnected": isAgentConnected,
                "songFeatureEnabled": isSongFeatureEnabled
            ]
        }
        let kind: AgentEventKind
        switch normalizedState {
        case "working", "work", "busy", "running", "thinking", "work_active":
            kind = .working
        case "complete", "completed", "done", "success", "work_complete":
            kind = .complete
        case "wait", "waiting", "permission", "input", "work_wait":
            kind = .wait
        case "limit", "token_limit", "rate_limit", "quota", "warning", "error", "work_limit":
            kind = .limit
        case "clear", "idle", "reset", "stop":
            kind = .clear
        default:
            return ["ok": false, "error": "Unsupported state: \(state)"]
        }

        guard let targetID = resolveCharacterID(forTool: tool, explicitCharacter: explicitCharacter) else {
            return [
                "ok": true,
                "tool": tool ?? "default",
                "applied": false,
                "reason": "Tool is mapped to none"
            ]
        }
        var summonedNow = false

        if !isCharacterActive(id: targetID) {
            let autoSummon = specBundle.characterFSM.agentIntegration?.autoSummonMappedCharacter ?? true
            if kind != .clear && autoSummon {
                summonedNow = spawnCharacter(id: targetID)
                if summonedNow {
                    delegate?.overlayViewDidChangeActiveCharacters()
                }
            }
        }

        guard let entity = characters.first(where: { $0.profile.id == targetID }) else {
            return [
                "ok": true,
                "character": targetID,
                "applied": false,
                "reason": "Character not active"
            ]
        }

        let oldRect = entity.dirtyRect
        entity.applyAgentEvent(kind, message: message)
        lastVisualFingerprints.removeValue(forKey: entity.instanceID)
        invalidateVirtualRect(oldRect.union(entity.dirtyRect))

        return [
            "ok": true,
            "tool": tool ?? "default",
            "character": targetID,
            "state": entity.state.rawValue,
            "autoSummoned": summonedNow
        ]
    }

    public func agentStatusSnapshot() -> [String: Any] {
        let activeList: [[String: Any]] = characters.map { char in
            [
                "id": char.profile.id,
                "displayName": char.profile.displayName,
                "state": char.state.rawValue,
                "speech": char.activeSpeechText ?? ""
            ]
        }
        let baseMapping = specBundle.characterFSM.agentIntegration?.toolCharacterMapping ?? [:]
        let fallbackID = specBundle.characterFSM.defaultCharacters.first?.id ?? "hachiware"
        var effectiveMapping: [String: String] = [:]
        let tools = specBundle.characterFSM.agentIntegration?.configurableTools ?? [
            CharacterFSMSpec.ConfigurableToolSpec(id: "claude", displayName: "Claude Code"),
            CharacterFSMSpec.ConfigurableToolSpec(id: "chatgpt", displayName: "ChatGPT"),
            CharacterFSMSpec.ConfigurableToolSpec(id: "antigravity", displayName: "Antigravity")
        ]
        for t in tools {
            effectiveMapping[t.id] = UserPreferencesStore.shared.mappedCharacterID(
                forTool: t.id,
                specMapping: baseMapping,
                fallback: fallbackID
            )
        }
        return [
            "ok": true,
            "agentConnected": isAgentConnected,
            "songFeatureEnabled": isSongFeatureEnabled,
            "activeCharacters": activeList,
            "toolCharacterMapping": effectiveMapping,
            "chatGPTDesktopWatcher": DesktopAppWatcher.chatGPT.statusSnapshot(),
            "claudeDesktopWatcher": DesktopAppWatcher.claude.statusSnapshot()
        ]
    }

    public func wakeIfResting() -> [String: Any] {
        guard characters.isEmpty else {
            return [
                "ok": true,
                "wokeUp": false,
                "activeCount": characters.count
            ]
        }
        let fallbackChars = specBundle.physicsAndWorld.populationLimits.initialSpawnCharacters
        for id in UserPreferencesStore.shared.defaultStartupCharacters(fallback: fallbackChars) {
            _ = spawnCharacter(id: id)
        }
        if characters.isEmpty {
            let fallbackID = specBundle.characterFSM.defaultCharacters.first?.id ?? "hachiware"
            _ = spawnCharacter(id: fallbackID)
        }
        delegate?.overlayViewDidChangeActiveCharacters()
        return [
            "ok": true,
            "wokeUp": !characters.isEmpty,
            "activeCount": characters.count
        ]
    }

    // MARK: - Low-Resource Tick & Dirty-Rect Invalidation

    public var recommendedTimerInterval: TimeInterval {
        let coord = specBundle.physicsAndWorld.coordinateSystem
        if grabbedCharacter != nil ||
           windowTracker.isWindowRecentlyMoving ||
           characters.contains(where: { $0.isHighFrequencyState }) {
            return 1.0 / Double(coord.activeFrameRate) // 60 FPS only during drag / fall / jump / tumble / active window move
        }
        if characters.allSatisfy({ $0.state == .idle }) {
            return 1.0 / Double(coord.idleFrameRate) // 10 FPS when all characters are standing idle
        }
        return 1.0 / Double(coord.normalFrameRate) // 24 FPS normal walking / climbing / singing
    }

    public func stepSimulation() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.05, max(0.001, now - lastUpdateTimestamp))
        lastUpdateTimestamp = now

        // If user is actively dragging a character, track global mouse location directly so dragging works seamlessly across monitor boundaries!
        if let grabbed = grabbedCharacter {
            let union = WindowTracker.virtualDesktopFrame
            let mouseLoc = NSEvent.mouseLocation
            let virtualPt = CGPoint(x: mouseLoc.x - union.minX, y: mouseLoc.y - union.minY)
            let oldRect = grabbed.dirtyRect
            grabbed.handleMouseDragged(to: virtualPt, dt: dt)
            invalidateVirtualRect(oldRect.union(grabbed.dirtyRect))
        }

        let needsFastPoll = grabbedCharacter != nil || characters.contains(where: { $0.isHighFrequencyState || $0.state == .climbWall })
        let platforms = windowTracker.pollPlatforms(force: false, highFrequency: needsFastPoll)
        let policy = specBundle.architecture.resourceOptimizationPolicy
        let useDirtyRect = policy.useDirtyRectInvalidation
        let skipUnchanged = policy.skipRedrawWhenVisualUnchanged ?? true
        let virtualBounds = CGRect(origin: .zero, size: WindowTracker.virtualDesktopFrame.size)
        var anyVisualChanged = false

        for char in characters {
            let prevRect = char.dirtyRect
            char.update(
                dt: dt,
                platforms: platforms,
                screenBounds: virtualBounds,
                wanderingEnabled: wanderingEnabled
            )
            let nextRect = char.dirtyRect
            let fp = char.visualFingerprint
            let changed = !skipUnchanged || lastVisualFingerprints[char.instanceID] != fp
            if changed {
                lastVisualFingerprints[char.instanceID] = fp
                anyVisualChanged = true
                if useDirtyRect {
                    invalidateVirtualRect(prevRect.union(nextRect))
                }
            }
        }

        if !useDirtyRect && anyVisualChanged {
            self.needsDisplay = true
            for mirror in mirrorViews { mirror.needsDisplay = true }
        }

        updateWindowClickThroughState()
    }

    /// Ensures each monitor's overlay window passes all mouse clicks through to underlying apps
    /// UNLESS the mouse cursor is currently inside one of the characters' hitboxes on that monitor (or dragging).
    public func updateWindowClickThroughState() {
        let union = WindowTracker.virtualDesktopFrame
        let mouseScreenLoc = NSEvent.mouseLocation
        let virtualMousePt = CGPoint(x: mouseScreenLoc.x - union.minX, y: mouseScreenLoc.y - union.minY)
        let isHoveringCharacter = characters.contains { $0.hitboxRect.contains(virtualMousePt) }
        let shouldIgnore = (grabbedCharacter == nil) && !isHoveringCharacter

        if let win = self.window, win.ignoresMouseEvents != shouldIgnore {
            win.ignoresMouseEvents = shouldIgnore
        }
        for mirror in mirrorViews {
            if let mWin = mirror.window, mWin.ignoresMouseEvents != shouldIgnore {
                mWin.ignoresMouseEvents = shouldIgnore
            }
        }
    }

    // MARK: - Mouse Events (Left Click / Hold / Drag / Release & Right Click Menu)

    public override func mouseDown(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        handleVirtualMouseDown(at: toVirtualPoint(localPt))
    }

    public override func mouseDragged(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        handleVirtualMouseDragged(to: toVirtualPoint(localPt))
    }

    public override func mouseUp(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        handleVirtualMouseUp(at: toVirtualPoint(localPt))
    }

    public override func rightMouseDown(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        handleVirtualRightMouseDown(at: toVirtualPoint(localPt), with: event, in: self)
    }

    public func handleVirtualMouseDown(at virtualPt: CGPoint) {
        if let target = characters.reversed().first(where: { $0.hitboxRect.contains(virtualPt) }) {
            let oldRect = target.dirtyRect
            grabbedCharacter = target
            target.handleMouseDown(at: virtualPt)
            invalidateVirtualRect(oldRect.union(target.dirtyRect))
        }
    }

    public func handleVirtualMouseDragged(to virtualPt: CGPoint) {
        guard let target = grabbedCharacter else { return }
        let oldRect = target.dirtyRect
        target.handleMouseDragged(to: virtualPt, dt: 1.0 / 60.0)
        invalidateVirtualRect(oldRect.union(target.dirtyRect))
    }

    public func handleVirtualMouseUp(at virtualPt: CGPoint) {
        guard let target = grabbedCharacter else { return }
        let oldRect = target.dirtyRect
        let wasDragged = (target.state == .draggedStruggle)
        target.handleMouseUp(at: virtualPt)
        grabbedCharacter = nil
        invalidateVirtualRect(oldRect.union(target.dirtyRect))
        updateWindowClickThroughState()

        let openOnClick = specBundle.characterFSM.agentIntegration?.openLinkedAppOnCharacterClick ?? true
        if !wasDragged && openOnClick,
           let linkedTool = linkedToolID(forCharacter: target.profile.id) {
            AgentAppLauncher.openApp(forTool: linkedTool)
        }
    }

    private var claudeHooksLeadUntil = Date.distantPast

    private func configurableToolsList() -> [CharacterFSMSpec.ConfigurableToolSpec] {
        return specBundle.characterFSM.agentIntegration?.configurableTools ?? [
            CharacterFSMSpec.ConfigurableToolSpec(id: "claude", displayName: "Claude Code"),
            CharacterFSMSpec.ConfigurableToolSpec(id: "chatgpt", displayName: "ChatGPT"),
            CharacterFSMSpec.ConfigurableToolSpec(id: "antigravity", displayName: "Antigravity")
        ]
    }

    private func linkedToolID(forCharacter characterID: String) -> String? {
        let baseMapping = specBundle.characterFSM.agentIntegration?.toolCharacterMapping ?? [:]
        let fallbackID = specBundle.characterFSM.defaultCharacters.first?.id ?? "hachiware"
        let toolIDs = configurableToolsList().map { $0.id }
        return UserPreferencesStore.shared.linkedToolID(
            forCharacter: characterID,
            allToolIDs: toolIDs,
            specMapping: baseMapping,
            fallback: fallbackID
        )
    }

    public func handleVirtualRightMouseDown(at virtualPt: CGPoint, with event: NSEvent, in view: NSView) {
        guard let target = characters.reversed().first(where: { $0.hitboxRect.contains(virtualPt) }) else {
            return
        }
        rightClickedCharacter = target
        let menu = buildContextMenu(for: target)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func buildContextMenu(for character: CharacterEntity) -> NSMenu {
        let menu = NSMenu(title: character.profile.displayName)

        let headerItem = NSMenuItem(title: "🐾 \(character.profile.displayName)", action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let wanderItem = NSMenuItem(
            title: wanderingEnabled ? "자율 이동 멈추기 (Pause Wandering)" : "자율 이동 켜기 (Resume Wandering)",
            action: #selector(contextToggleWandering),
            keyEquivalent: ""
        )
        wanderItem.target = self
        menu.addItem(wanderItem)

        let songStatusSuffix = isAgentConnected ? " (AI 연결됨)" : ""
        let songItem = NSMenuItem(
            title: (isSongFeatureEnabled ? "노래 기능: 켜짐" : "노래 기능: 꺼짐") + songStatusSuffix,
            action: #selector(contextToggleSongFeature),
            keyEquivalent: ""
        )
        songItem.state = isSongFeatureEnabled ? .on : .off
        songItem.target = self
        menu.addItem(songItem)

        menu.addItem(makeScaleSliderMenuItem())

        menu.addItem(.separator())

        let restSelfItem = NSMenuItem(
            title: "\(character.profile.displayName) 휴식",
            action: #selector(contextRestClickedCharacter),
            keyEquivalent: ""
        )
        restSelfItem.target = self
        menu.addItem(restSelfItem)

        let rosterSubmenu = NSMenu(title: "캐릭터 소환 / 휴식")
        for profile in specBundle.characterFSM.defaultCharacters {
            let active = isCharacterActive(id: profile.id)
            let actionWord = active ? "휴식" : "소환"
            let item = NSMenuItem(
                title: "\(profile.displayName) \(actionWord)",
                action: #selector(contextToggleCharacter(_:)),
                keyEquivalent: ""
            )
            item.state = active ? .on : .off
            item.representedObject = profile.id
            item.target = self
            rosterSubmenu.addItem(item)
        }
        let rosterMenuItem = NSMenuItem(title: "캐릭터 소환 / 휴식 설정", action: nil, keyEquivalent: "")
        rosterMenuItem.submenu = rosterSubmenu
        menu.addItem(rosterMenuItem)

        menu.addItem(makeDefaultStartupSubmenuItem())
        menu.addItem(makeAgentMappingSubmenuItem())
        menu.addItem(makeAgentAutoConnectSubmenuItem())

        menu.addItem(.separator())

        let loginItem = NSMenuItem(
            title: "시작프로그램 등록 (로그인 시 자동 실행)",
            action: #selector(contextToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.state = LaunchAtLoginManager.shared.isEnabled ? .on : .off
        loginItem.target = self
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "종료 (Quit)", action: #selector(contextQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func contextToggleWandering() {
        delegate?.overlayViewRequestToggleWandering()
    }

    @objc private func contextToggleSongFeature() {
        delegate?.overlayViewRequestToggleSongFeature()
    }

    public func makeAgentMappingSubmenuItem() -> NSMenuItem {
        let rootSubmenu = NSMenu(title: "AI 모델 ↔ 캐릭터 연결")
        let baseMapping = specBundle.characterFSM.agentIntegration?.toolCharacterMapping ?? [:]
        let fallbackID = specBundle.characterFSM.defaultCharacters.first?.id ?? "hachiware"
        let tools = configurableToolsList()

        // Snapshot current 1:1 assignments so we can show "(<Tool> 연결 중)" on already-used characters
        var ownerByCharacter: [String: String] = [:]
        for t in tools {
            let cid = UserPreferencesStore.shared.mappedCharacterID(
                forTool: t.id,
                specMapping: baseMapping,
                fallback: fallbackID
            )
            if cid != "none" {
                ownerByCharacter[cid] = t.displayName
            }
        }

        for tool in tools {
            let currentID = UserPreferencesStore.shared.mappedCharacterID(
                forTool: tool.id,
                specMapping: baseMapping,
                fallback: fallbackID
            )
            let currentLabel: String
            if currentID == "none" {
                currentLabel = "연결 안 함"
            } else {
                currentLabel = specBundle.characterFSM.defaultCharacters.first(where: { $0.id == currentID })?.displayName ?? currentID
            }

            let toolSubmenu = NSMenu(title: tool.displayName)
            for profile in specBundle.characterFSM.defaultCharacters {
                let otherOwner = (currentID != profile.id) ? ownerByCharacter[profile.id] : nil
                let itemTitle = otherOwner != nil ? "\(profile.displayName) (\(otherOwner!) 연결 중)" : profile.displayName
                let item = NSMenuItem(
                    title: itemTitle,
                    action: #selector(contextSelectToolCharacter(_:)),
                    keyEquivalent: ""
                )
                item.state = (currentID == profile.id) ? .on : .off
                item.representedObject = ["tool": tool.id, "character": profile.id]
                item.target = self
                toolSubmenu.addItem(item)
            }
            toolSubmenu.addItem(.separator())
            let noneItem = NSMenuItem(
                title: "연결 안 함 (None)",
                action: #selector(contextSelectToolCharacter(_:)),
                keyEquivalent: ""
            )
            noneItem.state = (currentID == "none") ? .on : .off
            noneItem.representedObject = ["tool": tool.id, "character": "none"]
            noneItem.target = self
            toolSubmenu.addItem(noneItem)

            let toolItem = NSMenuItem(
                title: "\(tool.displayName) → \(currentLabel)",
                action: nil,
                keyEquivalent: ""
            )
            toolItem.submenu = toolSubmenu
            rootSubmenu.addItem(toolItem)
        }

        let rootItem = NSMenuItem(title: "AI 모델 ↔ 캐릭터 연결 설정", action: nil, keyEquivalent: "")
        rootItem.submenu = rootSubmenu
        return rootItem
    }

    @objc private func contextSelectToolCharacter(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: String],
              let toolID = info["tool"],
              let charID = info["character"] else { return }
        let baseMapping = specBundle.characterFSM.agentIntegration?.toolCharacterMapping ?? [:]
        let fallbackID = specBundle.characterFSM.defaultCharacters.first?.id ?? "hachiware"
        let toolIDs = configurableToolsList().map { $0.id }
        UserPreferencesStore.shared.setMappedCharacterID(
            charID,
            forTool: toolID,
            allToolIDs: toolIDs,
            specMapping: baseMapping,
            fallback: fallbackID
        )
        delegate?.overlayViewDidChangeActiveCharacters()
    }

    public func makeAgentAutoConnectSubmenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "AI 툴 자동 연결 설정")

        let claudeOn = AgentIntegrationInstaller.shared.isClaudeHooksInstalled()
        let claudeItem = NSMenuItem(
            title: claudeOn ? "Claude Code 연결됨" : "Claude Code 자동 연결하기",
            action: #selector(contextToggleClaudeHooks),
            keyEquivalent: ""
        )
        claudeItem.state = claudeOn ? .on : .off
        claudeItem.target = self
        submenu.addItem(claudeItem)

        let agyOn = AgentIntegrationInstaller.shared.isAntigravityHooksInstalled()
        let agyItem = NSMenuItem(
            title: agyOn ? "Antigravity 연결됨" : "Antigravity 자동 연결하기",
            action: #selector(contextToggleAntigravityHooks),
            keyEquivalent: ""
        )
        agyItem.state = agyOn ? .on : .off
        agyItem.target = self
        submenu.addItem(agyItem)

        let codexOn = AgentIntegrationInstaller.shared.isCodexHooksInstalled()
        let codexItem = NSMenuItem(
            title: codexOn ? "ChatGPT (Codex) 연결됨" : "ChatGPT (Codex) 자동 연결하기",
            action: #selector(contextToggleCodexHooks),
            keyEquivalent: ""
        )
        codexItem.state = codexOn ? .on : .off
        codexItem.target = self
        submenu.addItem(codexItem)

        for (watcher, name) in [(DesktopAppWatcher.claude, "Claude 앱 감시 (클라우드/채팅)"),
                                (DesktopAppWatcher.chatGPT, "ChatGPT 앱 감시 (이미지/채팅)")] {
            let item = NSMenuItem(title: name, action: #selector(contextToggleDesktopWatcher(_:)), keyEquivalent: "")
            if !UserPreferencesStore.shared.isDesktopWatcherEnabled(tool: watcher.tool) {
                item.title += ": 꺼짐"
                item.state = .off
            } else if AXIsProcessTrusted() {
                item.title += ": 켜짐"
                item.state = .on
            } else {
                item.title += ": 접근성 권한 필요"
                item.state = .mixed
            }
            item.representedObject = watcher
            item.target = self
            submenu.addItem(item)
        }

        let diagnosticsItem = NSMenuItem(
            title: "Claude 인식 진단 파일 저장",
            action: #selector(contextSaveClaudeDiagnostics),
            keyEquivalent: ""
        )
        diagnosticsItem.target = self
        submenu.addItem(diagnosticsItem)

        submenu.addItem(.separator())

        let gptItem = NSMenuItem(
            title: "ChatGPT 확장프로그램 폴더 열기",
            action: #selector(contextOpenChatGPTExtensionFolder),
            keyEquivalent: ""
        )
        gptItem.target = self
        submenu.addItem(gptItem)

        let rootItem = NSMenuItem(title: "AI 툴 자동 연결 설정", action: nil, keyEquivalent: "")
        rootItem.submenu = submenu
        return rootItem
    }

    @objc private func contextToggleClaudeHooks() {
        AgentIntegrationInstaller.shared.toggleClaudeHooks()
        delegate?.overlayViewDidChangeActiveCharacters()
    }

    @objc private func contextToggleAntigravityHooks() {
        AgentIntegrationInstaller.shared.toggleAntigravityHooks()
        delegate?.overlayViewDidChangeActiveCharacters()
    }

    @objc private func contextToggleCodexHooks() {
        AgentIntegrationInstaller.shared.toggleCodexHooks()
        delegate?.overlayViewDidChangeActiveCharacters()
    }

    @objc private func contextToggleDesktopWatcher(_ sender: NSMenuItem) {
        guard let watcher = sender.representedObject as? DesktopAppWatcher else { return }
        let enabled = UserPreferencesStore.shared.isDesktopWatcherEnabled(tool: watcher.tool)
        let trusted = AXIsProcessTrusted()
        if enabled && !trusted {
            watcher.requestAccessibilityPermissionIfNeeded(promptUser: true)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            delegate?.overlayViewDidChangeActiveCharacters()
            return
        }

        UserPreferencesStore.shared.setDesktopWatcherEnabled(!enabled, tool: watcher.tool)
        if !enabled && !trusted {
            watcher.requestAccessibilityPermissionIfNeeded(promptUser: true)
        }
        delegate?.overlayViewDidChangeActiveCharacters()
    }

    @objc private func contextSaveClaudeDiagnostics() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ChiikawaDesktop")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("claude-ui.txt")
        DesktopAppWatcher.claude.writeDiagnostics(to: file) { ok in
            if ok { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
    }

    @objc private func contextOpenChatGPTExtensionFolder() {
        AgentIntegrationInstaller.shared.openChatGPTExtensionFolder()
    }

    public func makeScaleSliderMenuItem() -> NSMenuItem {
        let range = specBundle.physicsAndWorld.characterDimensions.scaleRange
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 54))

        let titleLabel = NSTextField(labelWithString: formatScaleLabel(currentScale, range: range))
        titleLabel.font = NSFont.menuFont(ofSize: 12)
        titleLabel.textColor = NSColor.labelColor
        titleLabel.frame = NSRect(x: 18, y: 30, width: 184, height: 18)
        titleLabel.identifier = NSUserInterfaceItemIdentifier("scaleTitleLabel")
        container.addSubview(titleLabel)

        let slider = NSSlider(
            value: currentScale,
            minValue: range.min,
            maxValue: range.max,
            target: self,
            action: #selector(scaleSliderChanged(_:))
        )
        slider.isContinuous = true
        slider.numberOfTickMarks = range.numberOfTickMarks
        slider.allowsTickMarkValuesOnly = false
        slider.tickMarkPosition = .below
        slider.frame = NSRect(x: 18, y: 4, width: 184, height: 24)
        container.addSubview(slider)

        let item = NSMenuItem()
        item.view = container
        return item
    }

    private func formatScaleLabel(_ scale: Double, range: PhysicsAndWorldSpec.CharacterDimensionsSpec.ScaleRangeSpec) -> String {
        let span = range.max - range.min
        let fraction = span > 0 ? max(0.0, min(1.0, (scale - range.min) / span)) : 0.5
        let labels = range.tierLabels.count == 5 ? range.tierLabels : ["아주 작게", "작게", "보통", "크게", "아주 크게"]
        // Map 0.0..1.0 to the nearest of the 5 tick positions (0.0, 0.25, 0.50, 0.75, 1.0)
        let tierIndex = min(4, max(0, Int(round(fraction * 4.0))))
        return "캐릭터 크기: \(labels[tierIndex])"
    }

    @objc private func scaleSliderChanged(_ sender: NSSlider) {
        let range = specBundle.physicsAndWorld.characterDimensions.scaleRange
        let span = range.max - range.min
        var rawValue = sender.doubleValue

        if span > 0 {
            let fraction = (rawValue - range.min) / span
            // Magnetic snap (detent) near 1/4, 2/4, 3/4 positions
            for detent in range.detentFractions {
                if abs(fraction - detent) <= range.detentSnapRadiusFraction {
                    rawValue = range.min + detent * span
                    sender.doubleValue = rawValue
                    break
                }
            }
        }

        if let container = sender.superview,
           let label = container.subviews.first(where: { $0.identifier?.rawValue == "scaleTitleLabel" }) as? NSTextField {
            label.stringValue = formatScaleLabel(rawValue, range: range)
        }
        delegate?.overlayViewRequestSetScale(rawValue)
    }

    @objc private func contextRestClickedCharacter() {
        if let target = rightClickedCharacter {
            delegate?.overlayViewRequestToggleCharacter(characterID: target.profile.id)
        }
    }

    @objc private func contextToggleCharacter(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            delegate?.overlayViewRequestToggleCharacter(characterID: id)
        }
    }

    public func makeDefaultStartupSubmenuItem() -> NSMenuItem {
        let sub = NSMenu(title: "기본 시작 설정 (Default)")
        let fallbackChars = specBundle.physicsAndWorld.populationLimits.initialSpawnCharacters
        let range = specBundle.physicsAndWorld.characterDimensions.scaleRange

        let charHeader = NSMenuItem(title: "시작 시 기본 소환 캐릭터 (복수 선택 가능)", action: nil, keyEquivalent: "")
        charHeader.isEnabled = false
        sub.addItem(charHeader)

        for profile in specBundle.characterFSM.defaultCharacters {
            let selected = UserPreferencesStore.shared.isStartupCharacterSelected(id: profile.id, fallback: fallbackChars)
            let item = NSMenuItem(
                title: profile.displayName,
                action: #selector(contextToggleDefaultStartupCharacter(_:)),
                keyEquivalent: ""
            )
            item.state = selected ? .on : .off
            item.representedObject = profile.id
            item.target = self
            sub.addItem(item)
        }

        sub.addItem(.separator())

        let scaleHeader = NSMenuItem(title: "시작 시 기본 캐릭터 크기", action: nil, keyEquivalent: "")
        scaleHeader.isEnabled = false
        sub.addItem(scaleHeader)

        let savedDefaultScale = UserPreferencesStore.shared.defaultStartupScale(fallback: range.default)
        let labels = range.tierLabels.count == 5 ? range.tierLabels : ["아주 작게", "작게", "보통", "크게", "아주 크게"]
        let span = range.max - range.min

        for i in 0..<5 {
            let fraction = Double(i) * 0.25
            let tierScale = range.min + fraction * span
            let sItem = NSMenuItem(
                title: labels[i],
                action: #selector(contextSelectDefaultStartupScale(_:)),
                keyEquivalent: ""
            )
            sItem.state = abs(savedDefaultScale - tierScale) < 0.03 ? .on : .off
            sItem.representedObject = tierScale
            sItem.target = self
            sub.addItem(sItem)
        }

        let parent = NSMenuItem(title: "기본 시작 설정 (캐릭터 / 크기)", action: nil, keyEquivalent: "")
        parent.submenu = sub
        return parent
    }

    @objc private func contextToggleDefaultStartupCharacter(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            delegate?.overlayViewRequestToggleDefaultStartupCharacter(characterID: id)
        }
    }

    @objc private func contextSelectDefaultStartupScale(_ sender: NSMenuItem) {
        if let scale = sender.representedObject as? Double {
            delegate?.overlayViewRequestSetDefaultStartupScale(scale)
        }
    }

    @objc private func contextToggleLaunchAtLogin() {
        delegate?.overlayViewRequestToggleLaunchAtLogin()
    }

    @objc private func contextQuit() {
        delegate?.overlayViewRequestQuit()
    }

    // MARK: - Vector Placeholder Rendering (Chiikawa Style)

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawCharacters(in: ctx, dirtyRect: dirtyRect, virtualOffset: virtualOffset)
    }

    public func drawCharacters(in ctx: CGContext, dirtyRect: NSRect, virtualOffset: CGPoint) {
        ctx.saveGState()
        ctx.translateBy(x: -virtualOffset.x, y: -virtualOffset.y)
        let virtualDirty = dirtyRect.offsetBy(dx: virtualOffset.x, dy: virtualOffset.y)

        for char in characters {
            guard char.dirtyRect.intersects(virtualDirty) else { continue }
            drawCharacter(char, in: ctx)
        }
        ctx.restoreGState()
    }

    private func drawCharacter(_ char: CharacterEntity, in ctx: CGContext) {
        ctx.saveGState()

        let w = CGFloat(char.width)
        let h = CGFloat(char.height)
        let centerX = CGFloat(char.x)
        let baseY = CGFloat(char.y)
        let phase = CGFloat(char.animPhase)

        // Compute posture offsets & rotations per FSM state
        var bobY: CGFloat = 0.0
        var tiltAngle: CGFloat = 0.0
        var squashX: CGFloat = 1.0
        var squashY: CGFloat = 1.0

        switch char.state {
        case .idle:
            bobY = sin(phase * 3.2) * 1.8
            squashY = 1.0 + sin(phase * 3.2) * 0.02
        case .walk:
            bobY = abs(sin(phase * 9.5)) * 5.5
            tiltAngle = sin(phase * 9.5) * 0.11
        case .jumpStep:
            squashX = 0.94
            squashY = 1.08
            tiltAngle = (char.facingRight ? -1.0 : 1.0) * 0.12
        case .climbWall:
            bobY = abs(sin(phase * 13.0)) * 3.5
            tiltAngle = (char.climbingOnLeftEdge ? 1.0 : -1.0) * 0.18 + sin(phase * 13.0) * 0.06
        case .climbRest:
            bobY = sin(phase * 6.5) * 2.0
            squashX = 1.04 + sin(phase * 6.5) * 0.03
            squashY = 0.96 - sin(phase * 6.5) * 0.03
            tiltAngle = (char.climbingOnLeftEdge ? 1.0 : -1.0) * 0.10
        case .cryClick:
            bobY = abs(sin(phase * 22.0)) * 2.5
            tiltAngle = sin(phase * 28.0) * 0.08
            squashX = 1.04
            squashY = 0.96
        case .draggedStruggle:
            bobY = sin(phase * 25.0) * 3.5
            tiltAngle = sin(phase * 24.0) * 0.24
            squashX = 0.94
            squashY = 1.07
        case .fall, .fallFromGrab:
            squashX = 0.90
            squashY = 1.10
            tiltAngle = sin(phase * 14.0) * 0.14
        case .tumble:
            // Falling over / lying down motion then bouncing back up
            let progress = min(1.0, CGFloat(char.stateElapsed / max(0.1, char.targetStateDuration)))
            if progress < 0.72 {
                tiltAngle = (char.facingRight ? -1.0 : 1.0) * (.pi * 0.45)
                bobY = -h * 0.12
                squashX = 1.12
                squashY = 0.88
            } else {
                let recover = (progress - 0.72) / 0.28
                tiltAngle = (char.facingRight ? -1.0 : 1.0) * (.pi * 0.45) * (1.0 - recover)
                bobY = sin(recover * .pi) * 8.0
            }
        case .workActive:
            bobY = abs(sin(phase * 10.0)) * 2.0
            tiltAngle = sin(phase * 10.0) * 0.04
        case .workComplete:
            bobY = abs(sin(phase * 12.0)) * 7.0
            squashY = 1.0 + abs(sin(phase * 12.0)) * 0.05
        case .workWait:
            bobY = sin(phase * 4.5) * 2.0
            tiltAngle = sin(phase * 3.0) * 0.08
        case .workLimit:
            bobY = sin(phase * 16.0) * 1.5
            squashX = 1.05
            squashY = 0.94
        }

        let bodyCenterX = centerX
        let bodyCenterY = baseY + h * 0.45 + bobY

        // Soft ground shadow when near platform (skip while climbing vertical wall or jumping)
        if let support = char.currentPlatform, char.state != .climbWall && char.state != .climbRest && char.state != .jumpStep {
            let shadowW = w * 0.62
            let shadowH: CGFloat = 8.0
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.18).cgColor)
            ctx.fillEllipse(in: CGRect(
                x: centerX - shadowW * 0.5,
                y: CGFloat(support.y) - shadowH * 0.5,
                width: shadowW,
                height: shadowH
            ))
        }

        // Check if custom PNG sprite frames exist in assets/<id>/<state>/*.png
        if let customSprite = spriteRepository.frame(
            for: char.profile.id,
            state: char.state,
            stateElapsed: char.stateElapsed,
            animPhase: char.animPhase
        ) {
            ctx.saveGState()
            ctx.translateBy(x: centerX, y: baseY + (char.state == .climbWall || char.state == .climbRest ? bobY : 0))
            if char.state == .climbWall || char.state == .climbRest || char.state == .jumpStep {
                ctx.rotate(by: tiltAngle)
            }
            let isSongPose = char.state == .cryClick && char.profile.playsSongOnClick
            let facing: CGFloat = char.facingRight ? 1.0 : -1.0
            ctx.scaleBy(x: (isSongPose ? 1.0 : squashX) * facing, y: isSongPose ? 1.0 : squashY)
            let renderScale = CGFloat(char.spriteRenderScale)
            let spriteWidth = w * renderScale
            let spriteHeight = h * renderScale * CGFloat(customSprite.height) / CGFloat(customSprite.width)
            let spriteRect = CGRect(x: -spriteWidth * 0.5, y: 0, width: spriteWidth, height: spriteHeight)
            ctx.interpolationQuality = .high
            ctx.draw(customSprite, in: spriteRect)

            // Draw cute sweat drops when resting mid-climb
            if char.state == .climbRest {
                let sweatColor = NSColor(calibratedRed: 0.40, green: 0.78, blue: 1.0, alpha: 0.90)
                ctx.setFillColor(sweatColor.cgColor)
                let dropOffset = (phase * 18.0).truncatingRemainder(dividingBy: 10.0)
                ctx.fillEllipse(in: CGRect(x: spriteWidth * 0.28, y: h * renderScale * 0.62 - dropOffset, width: 6.5, height: 9.5))
                ctx.fillEllipse(in: CGRect(x: -spriteWidth * 0.34, y: h * renderScale * 0.56 - dropOffset * 0.7, width: 5.5, height: 8.5))
            }
            ctx.restoreGState()

            if let text = char.activeSpeechText {
                drawSpeechBubble(text: text, centerX: centerX, topY: baseY + spriteHeight + 4.0, in: ctx)
            }
            ctx.restoreGState()
            return
        }

        ctx.saveGState()
        ctx.translateBy(x: bodyCenterX, y: bodyCenterY)
        ctx.rotate(by: tiltAngle)
        ctx.scaleBy(x: squashX * (char.facingRight ? 1.0 : -1.0), y: squashY)

        let primaryColor = NSColor.fromHex(char.profile.primaryColorHex)
        let accentColor = NSColor.fromHex(char.profile.accentColorHex)
        let outlineColor = NSColor(calibratedRed: 0.22, green: 0.18, blue: 0.18, alpha: 1.0)

        // 1. Draw Ears / Tail behind body
        drawEarsAndTail(style: char.profile.earStyle, w: w, h: h, primary: primaryColor, accent: accentColor, outline: outlineColor, in: ctx)

        // 2. Draw Main Chubby Body
        let bodyW = w * 0.76
        let bodyH = h * 0.68
        let bodyRect = CGRect(x: -bodyW * 0.5, y: -bodyH * 0.5, width: bodyW, height: bodyH)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: bodyW * 0.44, cornerHeight: bodyH * 0.44, transform: nil)

        ctx.addPath(bodyPath)
        ctx.setFillColor(primaryColor.cgColor)
        ctx.fillPath()

        // Hachiware blue forehead pattern
        if char.profile.earStyle == "pointed_blue" {
            ctx.saveGState()
            ctx.addPath(bodyPath)
            ctx.clip()
            ctx.setFillColor(accentColor.cgColor)
            let leftPart = CGMutablePath()
            leftPart.move(to: CGPoint(x: 0, y: bodyH * 0.22))
            leftPart.addLine(to: CGPoint(x: -bodyW * 0.55, y: bodyH * 0.05))
            leftPart.addLine(to: CGPoint(x: -bodyW * 0.55, y: bodyH * 0.6))
            leftPart.addLine(to: CGPoint(x: 0, y: bodyH * 0.6))
            leftPart.closeSubpath()

            leftPart.move(to: CGPoint(x: 0, y: bodyH * 0.22))
            leftPart.addLine(to: CGPoint(x: bodyW * 0.55, y: bodyH * 0.05))
            leftPart.addLine(to: CGPoint(x: bodyW * 0.55, y: bodyH * 0.6))
            leftPart.addLine(to: CGPoint(x: 0, y: bodyH * 0.6))
            leftPart.closeSubpath()
            ctx.addPath(leftPart)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.addPath(bodyPath)
        ctx.setStrokeColor(outlineColor.cgColor)
        ctx.setLineWidth(2.6)
        ctx.strokePath()

        // 3. Draw Short Arms & Feet (flailing when struggling!)
        drawLimbs(state: char.state, phase: phase, bodyW: bodyW, bodyH: bodyH, primary: primaryColor, outline: outlineColor, in: ctx)

        // 4. Draw Face (Eyes, Blush, Mouth, Tears)
        drawFace(char: char, phase: phase, bodyW: bodyW, bodyH: bodyH, outline: outlineColor, in: ctx)

        ctx.restoreGState()

        // 5. Draw Speech Bubble above character if active
        if let text = char.activeSpeechText {
            drawSpeechBubble(text: text, centerX: centerX, topY: bodyCenterY + h * 0.52, in: ctx)
        }

        ctx.restoreGState()
    }

    private func drawEarsAndTail(
        style: String,
        w: CGFloat,
        h: CGFloat,
        primary: NSColor,
        accent: NSColor,
        outline: NSColor,
        in ctx: CGContext
    ) {
        ctx.setLineWidth(2.5)
        ctx.setStrokeColor(outline.cgColor)

        switch style {
        case "long_rabbit": // Usagi long ears
            for sign: CGFloat in [-1.0, 1.0] {
                ctx.saveGState()
                ctx.translateBy(x: sign * w * 0.16, y: h * 0.26)
                ctx.rotate(by: -sign * 0.12)
                let earRect = CGRect(x: -w * 0.08, y: 0, width: w * 0.16, height: h * 0.34)
                let path = CGPath(roundedRect: earRect, cornerWidth: w * 0.08, cornerHeight: w * 0.08, transform: nil)
                ctx.addPath(path)
                ctx.setFillColor(primary.cgColor)
                ctx.fillPath()
                ctx.addPath(path)
                ctx.strokePath()

                let innerRect = earRect.insetBy(dx: 3.5, dy: 5.0)
                ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.82, alpha: 0.8).cgColor)
                ctx.fillEllipse(in: innerRect)
                ctx.restoreGState()
            }
        case "pointed_blue": // Hachiware cat ears
            for sign: CGFloat in [-1.0, 1.0] {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: sign * w * 0.12, y: h * 0.25))
                path.addLine(to: CGPoint(x: sign * w * 0.26, y: h * 0.45))
                path.addLine(to: CGPoint(x: sign * w * 0.32, y: h * 0.16))
                path.closeSubpath()
                ctx.addPath(path)
                ctx.setFillColor(accent.cgColor)
                ctx.fillPath()
                ctx.addPath(path)
                ctx.strokePath()
            }
        case "fluffy_squirrel": // Momonga fluffy tail + round ears
            let tailRect = CGRect(x: -w * 0.52, y: -h * 0.15, width: w * 0.34, height: h * 0.46)
            ctx.setFillColor(accent.cgColor)
            ctx.fillEllipse(in: tailRect)
            ctx.strokeEllipse(in: tailRect)

            for sign: CGFloat in [-1.0, 1.0] {
                let earRect = CGRect(x: sign * w * 0.22 - w * 0.10, y: h * 0.22, width: w * 0.20, height: h * 0.20)
                ctx.setFillColor(primary.cgColor)
                ctx.fillEllipse(in: earRect)
                ctx.strokeEllipse(in: earRect)
            }
        default: // Chiikawa round bear ears
            for sign: CGFloat in [-1.0, 1.0] {
                let earRect = CGRect(x: sign * w * 0.23 - w * 0.10, y: h * 0.22, width: w * 0.20, height: h * 0.20)
                ctx.setFillColor(primary.cgColor)
                ctx.fillEllipse(in: earRect)
                ctx.strokeEllipse(in: earRect)
            }
        }
    }

    private func drawLimbs(
        state: CharacterStateID,
        phase: CGFloat,
        bodyW: CGFloat,
        bodyH: CGFloat,
        primary: NSColor,
        outline: NSColor,
        in ctx: CGContext
    ) {
        ctx.setFillColor(primary.cgColor)
        ctx.setStrokeColor(outline.cgColor)
        ctx.setLineWidth(2.4)

        let armSwing: CGFloat
        let legSwing: CGFloat
        switch state {
        case .draggedStruggle, .cryClick:
            armSwing = sin(phase * 34.0) * 9.0
            legSwing = cos(phase * 34.0) * 8.0
        case .walk, .climbWall, .jumpStep:
            armSwing = sin(phase * 12.0) * 5.0
            legSwing = sin(phase * 12.0) * 6.0
        default:
            armSwing = 0.0
            legSwing = 0.0
        }

        // Left & Right Arms
        for sign: CGFloat in [-1.0, 1.0] {
            let armY = (state == .draggedStruggle || state == .cryClick) ? bodyH * 0.05 + sign * armSwing : -bodyH * 0.05 + sign * armSwing
            let armRect = CGRect(x: sign * bodyW * 0.46 - 6.0, y: armY - 6.0, width: 12.0, height: 12.0)
            ctx.fillEllipse(in: armRect)
            ctx.strokeEllipse(in: armRect)
        }

        // Left & Right Feet
        for sign: CGFloat in [-1.0, 1.0] {
            let footY = -bodyH * 0.52 + (sign * legSwing * 0.6)
            let footRect = CGRect(x: sign * bodyW * 0.22 - 7.0, y: footY, width: 14.0, height: 11.0)
            ctx.fillEllipse(in: footRect)
            ctx.strokeEllipse(in: footRect)
        }
    }

    private func drawFace(
        char: CharacterEntity,
        phase: CGFloat,
        bodyW: CGFloat,
        bodyH: CGFloat,
        outline: NSColor,
        in ctx: CGContext
    ) {
        let eyeY = bodyH * 0.04
        let eyeOffsetX = bodyW * 0.19

        // Pink cheeks
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.70, alpha: 0.55).cgColor)
        for sign: CGFloat in [-1.0, 1.0] {
            let cheekRect = CGRect(x: sign * (eyeOffsetX + 7.0) - 6.5, y: eyeY - 9.0, width: 13.0, height: 8.0)
            ctx.fillEllipse(in: cheekRect)
        }

        ctx.setStrokeColor(outline.cgColor)
        ctx.setFillColor(outline.cgColor)
        ctx.setLineWidth(2.4)
        ctx.setLineCap(.round)

        switch char.state {
        case .cryClick, .draggedStruggle, .fallFromGrab:
            // Crying eyes (> <) + streaming tears!
            for sign: CGFloat in [-1.0, 1.0] {
                let cx = sign * eyeOffsetX
                ctx.beginPath()
                ctx.move(to: CGPoint(x: cx - sign * 4.5, y: eyeY + 4.0))
                ctx.addLine(to: CGPoint(x: cx + sign * 2.5, y: eyeY))
                ctx.addLine(to: CGPoint(x: cx - sign * 4.5, y: eyeY - 4.0))
                ctx.strokePath()

                // Animated tear drops
                let tearColor = NSColor(calibratedRed: 0.40, green: 0.75, blue: 1.0, alpha: 0.88)
                ctx.setFillColor(tearColor.cgColor)
                let tearDropOffset = (phase * 38.0).truncatingRemainder(dividingBy: 14.0)
                let tearRect = CGRect(
                    x: cx + sign * 3.0 - 3.5,
                    y: eyeY - 6.0 - tearDropOffset,
                    width: 7.0,
                    height: 10.0
                )
                ctx.fillEllipse(in: tearRect)
            }

            // Wailing open mouth
            let mouthRect = CGRect(x: -5.5, y: eyeY - 12.0, width: 11.0, height: 8.5)
            ctx.setFillColor(NSColor(calibratedRed: 0.92, green: 0.38, blue: 0.45, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: mouthRect)
            ctx.strokeEllipse(in: mouthRect)

        case .tumble:
            // Dizzy spiral / X eyes (@ @)
            for sign: CGFloat in [-1.0, 1.0] {
                let cx = sign * eyeOffsetX
                ctx.beginPath()
                ctx.move(to: CGPoint(x: cx - 4.0, y: eyeY - 4.0))
                ctx.addLine(to: CGPoint(x: cx + 4.0, y: eyeY + 4.0))
                ctx.move(to: CGPoint(x: cx - 4.0, y: eyeY + 4.0))
                ctx.addLine(to: CGPoint(x: cx + 4.0, y: eyeY - 4.0))
                ctx.strokePath()
            }
            // Wavy mouth
            ctx.beginPath()
            ctx.move(to: CGPoint(x: -4.0, y: eyeY - 9.0))
            ctx.addQuadCurve(to: CGPoint(x: 4.0, y: eyeY - 9.0), control: CGPoint(x: 0.0, y: eyeY - 5.0))
            ctx.strokePath()

        default:
            // Cute dark round eyes with white highlight
            for sign: CGFloat in [-1.0, 1.0] {
                let cx = sign * eyeOffsetX
                let eyeRect = CGRect(x: cx - 4.2, y: eyeY - 4.2, width: 8.4, height: 8.4)
                ctx.setFillColor(outline.cgColor)
                ctx.fillEllipse(in: eyeRect)

                let highlightRect = CGRect(x: cx - 2.2, y: eyeY + 0.5, width: 3.2, height: 3.2)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: highlightRect)
            }

            // Cute ω mouth
            ctx.beginPath()
            ctx.move(to: CGPoint(x: -5.0, y: eyeY - 7.5))
            ctx.addQuadCurve(to: CGPoint(x: 0.0, y: eyeY - 6.0), control: CGPoint(x: -2.5, y: eyeY - 10.5))
            ctx.addQuadCurve(to: CGPoint(x: 5.0, y: eyeY - 7.5), control: CGPoint(x: 2.5, y: eyeY - 10.5))
            ctx.strokePath()
        }
    }

    private func drawSpeechBubble(text: String, centerX: CGFloat, topY: CGFloat, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor(calibratedRed: 0.20, green: 0.16, blue: 0.16, alpha: 1.0)
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrStr.size()

        let padX: CGFloat = 10.0
        let padY: CGFloat = 5.0
        let bubbleW = textSize.width + padX * 2.0
        let bubbleH = textSize.height + padY * 2.0
        let bubbleRect = CGRect(
            x: centerX - bubbleW * 0.5,
            y: topY + 4.0,
            width: bubbleW,
            height: bubbleH
        )

        let path = CGPath(roundedRect: bubbleRect, cornerWidth: 10.0, cornerHeight: 10.0, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.94).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.25, green: 0.20, blue: 0.20, alpha: 0.85).cgColor)
        ctx.setLineWidth(1.6)
        ctx.strokePath()

        attrStr.draw(at: CGPoint(x: bubbleRect.minX + padX, y: bubbleRect.minY + padY))
        ctx.restoreGState()
    }
}

// MARK: - Secondary Monitor Mirror View

/// Dedicated per-monitor NSView for secondary displays so macOS "Displays have separate Spaces"
/// never clips characters when they walk or get dragged onto another monitor.
public final class MonitorMirrorView: NSView {
    private weak var primaryView: OverlayView?

    public init(frame: NSRect, primaryView: OverlayView) {
        self.primaryView = primaryView
        super.init(frame: frame)
        self.wantsLayer = true
        self.layer?.isOpaque = false
        self.layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }

    public var virtualOffset: CGPoint {
        guard let win = self.window else { return .zero }
        let union = WindowTracker.virtualDesktopFrame
        return CGPoint(x: win.frame.minX - union.minX, y: win.frame.minY - union.minY)
    }

    public func toVirtualPoint(_ localPt: CGPoint) -> CGPoint {
        let off = virtualOffset
        return CGPoint(x: localPt.x + off.x, y: localPt.y + off.y)
    }

    public func invalidateVirtualRect(_ virtualRect: CGRect) {
        let off = virtualOffset
        let localRect = virtualRect.offsetBy(dx: -off.x, dy: -off.y)
        if self.bounds.intersects(localRect) {
            self.setNeedsDisplay(localRect)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let primary = primaryView else { return }
        primary.drawCharacters(in: ctx, dirtyRect: dirtyRect, virtualOffset: virtualOffset)
    }

    public override func mouseDown(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        primaryView?.handleVirtualMouseDown(at: toVirtualPoint(localPt))
    }

    public override func mouseDragged(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        primaryView?.handleVirtualMouseDragged(to: toVirtualPoint(localPt))
    }

    public override func mouseUp(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        primaryView?.handleVirtualMouseUp(at: toVirtualPoint(localPt))
    }

    public override func rightMouseDown(with event: NSEvent) {
        let localPt = self.convert(event.locationInWindow, from: nil)
        primaryView?.handleVirtualRightMouseDown(at: toVirtualPoint(localPt), with: event, in: self)
    }
}

// MARK: - Hex Color Helper

extension NSColor {
    static func fromHex(_ hex: String) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (255, 253, 249)
        }
        return NSColor(
            calibratedRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: 1.0
        )
    }
}
