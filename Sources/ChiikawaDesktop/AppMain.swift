import AppKit
import ApplicationServices

@main
public final class AppDelegate: NSObject, NSApplicationDelegate, OverlayViewDelegate {
    private var specBundle: SpecBundle!
    private var windowTracker: WindowTracker!
    private var physicsWorld: PhysicsWorld!

    private var overlayWindow: NSWindow!
    private var secondaryWindows: [NSWindow] = []
    private var overlayView: OverlayView!
    private var statusItem: NSStatusItem!

    private var simulationTimer: Timer?
    private var currentTimerInterval: TimeInterval = 1.0 / 30.0
    private var isPausedForSleep: Bool = false
    private var agentBridgeServer: AgentBridgeServer?

    public static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // Runs as a lightweight menu-bar desktop pet without cluttering Dock
        app.run()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate instances in the same user session
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.count > 1 {
                NSApp.terminate(nil)
                return
            }
        }

        do {
            specBundle = try SpecBundle.loadDefault()
        } catch {
            NSLog("[ChiikawaDesktop] Failed to load spec/*.json: \(error)")
            NSApp.terminate(nil)
            return
        }

        windowTracker = WindowTracker(spec: specBundle.physicsAndWorld)
        physicsWorld = PhysicsWorld(spec: specBundle.physicsAndWorld)

        setupOverlayWindow()

        // Apply saved (or spec default) startup scale BEFORE spawning initial characters
        let fallbackScale = specBundle.physicsAndWorld.characterDimensions.scaleRange.default
        let startupScale = UserPreferencesStore.shared.defaultStartupScale(fallback: fallbackScale)
        overlayView.setScaleForAll(startupScale)

        // Spawn initial characters (user-configured default startup characters or spec fallback)
        // BEFORE building the status bar menu so the menu immediately reflects active count & "휴식" state!
        let fallbackChars = specBundle.physicsAndWorld.populationLimits.initialSpawnCharacters
        let startupChars = UserPreferencesStore.shared.defaultStartupCharacters(fallback: fallbackChars)
        for id in startupChars {
            _ = overlayView.spawnCharacter(id: id)
        }

        setupAgentBridgeServer()
        AgentIntegrationInstaller.shared.autoConfigureOnStartup()
        setupChatGPTDesktopWatcher()
        setupStatusBarMenu()
        setupWorkspaceObservers()

        scheduleAdaptiveTimer(interval: overlayView.recommendedTimerInterval)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        ChatGPTDesktopWatcher.shared.stop()
        agentBridgeServer?.stop()
    }

    private func setupChatGPTDesktopWatcher() {
        if UserPreferencesStore.shared.isChatGPTDesktopWatcherEnabled,
           !AXIsProcessTrusted(),
           !UserPreferencesStore.shared.hasAskedAXForChatGPT {
            UserPreferencesStore.shared.markAskedAXForChatGPT()
            ChatGPTDesktopWatcher.shared.requestAccessibilityPermissionIfNeeded(promptUser: true)
        }

        ChatGPTDesktopWatcher.shared.start(
            shouldWatch: { [weak self] in
                guard let self else { return false }
                guard UserPreferencesStore.shared.isChatGPTDesktopWatcherEnabled else { return false }
                return self.overlayView.resolveCharacterID(forTool: "chatgpt", explicitCharacter: nil) != nil
            },
            onStateEvent: { [weak self] state in
                guard let self else { return }
                _ = self.overlayView.handleAgentEvent(
                    tool: "chatgpt",
                    state: state,
                    message: nil,
                    explicitCharacter: nil
                )
            }
        )
    }

    private func setupAgentBridgeServer() {
        guard let cfg = specBundle.characterFSM.agentIntegration, cfg.enabled else { return }
        let server = AgentBridgeServer(
            port: cfg.port,
            onEvent: { [weak self] payload in
                guard let self else { return ["ok": false, "error": "App deallocated"] }
                return self.overlayView.handleAgentEvent(
                    tool: payload.tool,
                    state: payload.state,
                    message: payload.message,
                    explicitCharacter: payload.character
                )
            },
            onStatus: { [weak self] in
                guard let self else { return ["ok": false] }
                return self.overlayView.agentStatusSnapshot()
            },
            onWake: { [weak self] in
                guard let self else { return ["ok": false, "wokeUp": false] }
                return self.overlayView.wakeIfResting()
            }
        )
        server.start()
        self.agentBridgeServer = server
    }

    private func setupOverlayWindow() {
        let screens = NSScreen.screens
        let primaryFrame = screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        overlayWindow = makeTransparentOverlayWindow(frame: primaryFrame)

        overlayView = OverlayView(
            frame: NSRect(origin: .zero, size: primaryFrame.size),
            specBundle: specBundle,
            windowTracker: windowTracker,
            physicsWorld: physicsWorld
        )
        overlayView.delegate = self

        overlayWindow.contentView = overlayView
        overlayWindow.orderFrontRegardless()

        rebuildSecondaryMonitorWindows()
    }

    private func makeTransparentOverlayWindow(frame: NSRect) -> NSWindow {
        let win = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        win.ignoresMouseEvents = true
        win.acceptsMouseMovedEvents = true
        win.isReleasedWhenClosed = false
        return win
    }

    private func rebuildSecondaryMonitorWindows() {
        for win in secondaryWindows {
            win.orderOut(nil)
        }
        secondaryWindows.removeAll()
        overlayView.mirrorViews.removeAll()

        let screens = NSScreen.screens
        guard screens.count > 1 else { return }

        for screen in screens.dropFirst() {
            let sFrame = screen.frame
            let win = makeTransparentOverlayWindow(frame: sFrame)
            let mirror = MonitorMirrorView(
                frame: NSRect(origin: .zero, size: sFrame.size),
                primaryView: overlayView
            )
            win.contentView = mirror
            win.orderFrontRegardless()
            secondaryWindows.append(win)
            overlayView.mirrorViews.append(mirror)
        }
    }

    private func setupStatusBarMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.isVisible = true
        if let button = statusItem.button {
            if let symbol = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "치이카와 데스크톱") {
                symbol.isTemplate = true
                button.image = symbol
            } else {
                button.title = "🐾"
            }
            button.toolTip = "치이카와 데스크톱 (ChiikawaDesktop)"
        }
        rebuildStatusBarMenu()
    }

    private func rebuildStatusBarMenu() {
        let menu = NSMenu(title: "ChiikawaDesktop")
        let maxCount = specBundle.physicsAndWorld.populationLimits.maxConcurrentCharacters
        let currentCount = overlayView.characters.count

        let countItem = NSMenuItem(
            title: "현재 캐릭터: \(currentCount) / \(maxCount)명",
            action: nil,
            keyEquivalent: ""
        )
        countItem.isEnabled = false
        menu.addItem(countItem)
        menu.addItem(.separator())

        for profile in specBundle.characterFSM.defaultCharacters {
            let isActive = overlayView.isCharacterActive(id: profile.id)
            let actionWord = isActive ? "휴식" : "소환"
            let item = NSMenuItem(
                title: "\(profile.displayName) \(actionWord)",
                action: #selector(menuToggleCharacter(_:)),
                keyEquivalent: ""
            )
            item.state = isActive ? .on : .off
            item.representedObject = profile.id
            item.target = self
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let wanderItem = NSMenuItem(
            title: overlayView.wanderingEnabled ? "자율 돌아다니기: 켜짐" : "자율 돌아다니기: 꺼짐",
            action: #selector(menuToggleWandering),
            keyEquivalent: ""
        )
        wanderItem.state = overlayView.wanderingEnabled ? .on : .off
        wanderItem.target = self
        menu.addItem(wanderItem)

        let songSuffix = overlayView.isAgentConnected ? " (AI 연결됨)" : ""
        let songItem = NSMenuItem(
            title: (overlayView.isSongFeatureEnabled ? "노래 기능: 켜짐" : "노래 기능: 꺼짐") + songSuffix,
            action: #selector(menuToggleSongFeature),
            keyEquivalent: ""
        )
        songItem.state = overlayView.isSongFeatureEnabled ? .on : .off
        songItem.target = self
        menu.addItem(songItem)

        menu.addItem(.separator())
        menu.addItem(overlayView.makeScaleSliderMenuItem())
        menu.addItem(.separator())

        menu.addItem(overlayView.makeDefaultStartupSubmenuItem())
        menu.addItem(overlayView.makeAgentMappingSubmenuItem())
        menu.addItem(overlayView.makeAgentAutoConnectSubmenuItem())

        let loginItem = NSMenuItem(
            title: "시작프로그램 등록 (로그인 시 자동 실행)",
            action: #selector(menuToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.state = LaunchAtLoginManager.shared.isEnabled ? .on : .off
        loginItem.target = self
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "종료 (Quit)",
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    // MARK: - Low-Resource Adaptive Loop & OS Workspace Observers

    private func setupWorkspaceObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        // Immediately refresh platforms when user switches active app
        wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            _ = self.windowTracker.pollPlatforms(force: true)
        }

        // Resize overlay windows if monitor resolution, multi-monitor layout, or Dock geometry changes
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            WindowTracker.refreshMonitorCache()
            let primaryFrame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            self.overlayWindow.setFrame(primaryFrame, display: true)
            self.overlayView.frame = NSRect(origin: .zero, size: primaryFrame.size)
            self.rebuildSecondaryMonitorWindows()
            self.statusItem?.isVisible = true
            _ = self.windowTracker.pollPlatforms(force: true)
        }

        if specBundle.architecture.resourceOptimizationPolicy.sleepOnScreenLock {
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.isPausedForSleep = true
                ChatGPTDesktopWatcher.shared.setPaused(true)
                self?.simulationTimer?.invalidate()
                self?.simulationTimer = nil
            }

            wsCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.isPausedForSleep = false
                ChatGPTDesktopWatcher.shared.setPaused(false)
                self.scheduleAdaptiveTimer(interval: self.overlayView.recommendedTimerInterval)
            }
        }
    }

    private func scheduleAdaptiveTimer(interval: TimeInterval) {
        simulationTimer?.invalidate()
        currentTimerInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = interval * 0.15 // Allows macOS timer coalescing for low CPU & energy impact
        RunLoop.main.add(timer, forMode: .common)
        simulationTimer = timer
    }

    private func tick() {
        guard !isPausedForSleep else { return }
        overlayView.stepSimulation()

        let desired = overlayView.recommendedTimerInterval
        if abs(desired - currentTimerInterval) > 0.004 {
            scheduleAdaptiveTimer(interval: desired)
        }
    }

    // MARK: - Menu Actions & OverlayViewDelegate

    @objc private func menuToggleCharacter(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            overlayViewRequestToggleCharacter(characterID: id)
        }
    }

    @objc private func menuToggleWandering() {
        overlayViewRequestToggleWandering()
    }

    @objc private func menuToggleSongFeature() {
        overlayViewRequestToggleSongFeature()
    }

    @objc private func menuSelectScale(_ sender: NSMenuItem) {
        if let scale = sender.representedObject as? Double {
            overlayViewRequestSetScale(scale)
        }
    }

    @objc private func menuToggleLaunchAtLogin() {
        overlayViewRequestToggleLaunchAtLogin()
    }

    @objc private func menuQuit() {
        overlayViewRequestQuit()
    }

    public func overlayViewRequestToggleCharacter(characterID: String) {
        overlayView.toggleCharacter(id: characterID)
        rebuildStatusBarMenu()
    }

    public func overlayViewRequestToggleDefaultStartupCharacter(characterID: String) {
        let fallback = specBundle.physicsAndWorld.populationLimits.initialSpawnCharacters
        let orderedIDs = specBundle.characterFSM.defaultCharacters.map { $0.id }
        UserPreferencesStore.shared.toggleStartupCharacter(id: characterID, fallback: fallback, orderedValidIDs: orderedIDs)
        rebuildStatusBarMenu()
    }

    public func overlayViewRequestSetDefaultStartupScale(_ scale: Double) {
        UserPreferencesStore.shared.setDefaultStartupScale(scale)
        overlayView.setScaleForAll(scale)
        rebuildStatusBarMenu()
    }

    public func overlayViewRequestToggleWandering() {
        overlayView.wanderingEnabled.toggle()
        rebuildStatusBarMenu()
    }

    public func overlayViewRequestToggleSongFeature() {
        overlayView.toggleSongFeatureByUser()
        rebuildStatusBarMenu()
    }

    public func overlayViewRequestSetScale(_ scale: Double) {
        overlayView.setScaleForAll(scale)
    }

    public func overlayViewDidChangeActiveCharacters() {
        rebuildStatusBarMenu()
    }

    public func overlayViewRequestToggleLaunchAtLogin() {
        _ = LaunchAtLoginManager.shared.toggle()
        rebuildStatusBarMenu()
    }

    public func overlayViewRequestQuit() {
        NSApp.terminate(nil)
    }
}
