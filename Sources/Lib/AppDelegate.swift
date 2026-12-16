import AppKit
import Carbon.HIToolbox
import SwiftUI
import Combine
import ServiceManagement

public class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var panels: [HUDPanel] = []
    private var store: AgentStore!
    private var expansionState: HUDExpansionState!
    private var ntfyConfig: NtfyConfig!
    private var themeConfig: ThemeConfig!
    private var soundConfig: SoundConfig!
    private var ntfyScheduler: NtfyScheduler!
    private var soundPlayer: SoundPlayer!
    #if DEBUG
    private var remoteServer: RemoteServer?
    #endif
    private var statusItem: NSStatusItem!
    #if DEBUG
    private var debugMenuItem: NSMenuItem!
    private var viewLogMenuItem: NSMenuItem!
    private var clearLogMenuItem: NSMenuItem!
    private var hookLogsMenuItem: NSMenuItem!
    #endif
    private var settingsWindow: NSWindow?
    private var themeWindow: NSWindow?
    #if DEBUG
    private var remoteWindow: NSWindow?
    #endif
    private var hotkeyWindow: NSWindow?
    private var hotkeyConfig: HotkeyConfig!
    private var hotkeyMenuItem: NSMenuItem!
    private var boardHotkeyWindow: NSWindow?
    private var boardHotkeyConfig: HotkeyConfig!
    private var boardHotkeyMenuItem: NSMenuItem!
    private var boardHotkeyRef: EventHotKeyRef?
    private var tagStore: TagStore!
    private var tagInference: TagInferenceCoordinator!
    private var boardController: BoardWindowController!
    private var historyStore: SessionHistoryStore!
    private var conductorStore: ConductorStore!
    private var orchestrateStore: OrchestrateStore!
    private var eventHandlerInstalled = false
    private var cancellables = Set<AnyCancellable>()
    private var hideWhileCollapsedMenuItem: NSMenuItem!
    private var hideWorkingMenuItem: NSMenuItem!
    private var hideIdleMenuItem: NSMenuItem!
    private var sortByPriorityMenuItem: NSMenuItem!
    private var conductorHUDMenuItem: NSMenuItem!
    private var prominentStateChangesMenuItem: NSMenuItem!
    private var hoverToExpandMenuItem: NSMenuItem!
    private var hotkeyRef: EventHotKeyRef?
    private var globalHotkeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var previousApp: NSRunningApplication?

    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        store = AgentStore(snoozeFileURL: AgentStore.defaultSnoozeFileURL)
        expansionState = HUDExpansionState()
        ntfyConfig = NtfyConfig()
        themeConfig = ThemeConfig()
        // Follow the system light/dark setting, or the pinned one, before any
        // window or view is created.
        themeConfig.applyAppearance()
        ntfyScheduler = NtfyScheduler(config: ntfyConfig)
        store.ntfyScheduler = ntfyScheduler
        soundConfig = SoundConfig()
        soundPlayer = SoundPlayer(config: soundConfig)
        store.soundPlayer = soundPlayer
        orchestrateStore = OrchestrateStore()
        store.orchestrateStore = orchestrateStore
        tagStore = TagStore()
        tagInference = TagInferenceCoordinator(agentStore: store, tagStore: tagStore)
        tagInference.start()
        historyStore = SessionHistoryStore()
        historyStore.start(agentStore: store, tagStore: tagStore)
        conductorStore = ConductorStore()
        conductorStore.start(agentStore: store, tagStore: tagStore)
        // Mirror the Conductor's order into the store so the HUD view and the
        // keyboard handler read the same list.
        conductorStore.$ranks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.store.conductorRanks = $0 }
            .store(in: &cancellables)
        conductorStore.$inFlightSessionIds
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.store.conductorInFlightIds = $0 }
            .store(in: &cancellables)
        // Mirror orchestrator tags so the HUD never auto-hides an orchestrator.
        tagStore.$assignments
            .receive(on: DispatchQueue.main)
            .sink { [weak self] assignments in
                self?.store.orchestratorTaggedSessionIds = Set(
                    assignments.filter { $0.value.contains { $0.tagId == AgentTag.orchestratorId } }.keys
                )
                self?.store.sessionTagIds = assignments.mapValues { Set($0.map(\.tagId)) }
            }
            .store(in: &cancellables)
        // Mirror the HUD tag filter. A filter change can shrink the agent list,
        // so the keyboard selection returns to the first card.
        tagStore.$hudFilter
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] filter in
                self?.store.hudTagFilter = filter
                self?.expansionState.selectedIndex = 0
            }
            .store(in: &cancellables)
        boardController = BoardWindowController(
            viewModel: BoardViewModel(
                store: store, tagStore: tagStore, themeConfig: themeConfig, inference: tagInference,
                history: historyStore, conductor: conductorStore
            )
        )
        #if DEBUG
        remoteServer = RemoteServer(agentStore: store)
        if UserDefaults.standard.bool(forKey: "remoteControlEnabled") {
            remoteServer?.start()
        }
        #endif
        rebuildPanels()

        // Rebuild panels when screen placement preference changes
        store.$screenPlacement
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildPanels() }
            .store(in: &cancellables)

        // Rebuild when monitor arrangement changes (e.g. plugging/unplugging displays)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildPanels() }
            .store(in: &cancellables)

        // Show/hide based on agent count
        store.$agents
            .receive(on: DispatchQueue.main)
            .sink { [weak self] agents in
                guard let self else { return }
                for panel in self.panels {
                    if agents.isEmpty {
                        panel.orderOut(nil)
                    } else {
                        panel.orderFront(nil)
                    }
                }
            }
            .store(in: &cancellables)

        // Grow/shrink the panels when the expanded view reveals overflow rows.
        expansionState.$expandedRowCount
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] rows in
                guard let self else { return }
                for panel in self.panels {
                    panel.setRowCount(rows)
                }
            }
            .store(in: &cancellables)

        // Menu bar status item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = MenuBarIcon.create(size: 18)
        }

        let menu = NSMenu()

        let agentDisplayMenu = NSMenu()

        hideWhileCollapsedMenuItem = NSMenuItem(title: "Hide When Collapsed", action: #selector(toggleHideWhileCollapsed), keyEquivalent: "")
        hideWhileCollapsedMenuItem.target = self
        hideWhileCollapsedMenuItem.state = store.hideWhileCollapsed ? .on : .off
        agentDisplayMenu.addItem(hideWhileCollapsedMenuItem)

        hideWorkingMenuItem = NSMenuItem(title: "Hide Working Agents", action: #selector(toggleHideWorking), keyEquivalent: "")
        hideWorkingMenuItem.target = self
        hideWorkingMenuItem.state = store.hideWorkingAgents ? .on : .off
        agentDisplayMenu.addItem(hideWorkingMenuItem)

        hideIdleMenuItem = NSMenuItem(title: "Hide Idle Agents", action: #selector(toggleHideIdle), keyEquivalent: "")
        hideIdleMenuItem.target = self
        hideIdleMenuItem.state = store.hideIdleAgents ? .on : .off
        hideIdleMenuItem.toolTip = "Hide sessions with no activity for the Idle After time. A session asking for permission stays visible."
        agentDisplayMenu.addItem(hideIdleMenuItem)

        sortByPriorityMenuItem = NSMenuItem(title: "Sort by Priority", action: #selector(toggleSortByPriority), keyEquivalent: "")
        sortByPriorityMenuItem.target = self
        sortByPriorityMenuItem.state = store.sortByPriority ? .on : .off
        agentDisplayMenu.addItem(sortByPriorityMenuItem)

        conductorHUDMenuItem = NSMenuItem(title: "Use Conductor Order", action: #selector(toggleConductorHUD), keyEquivalent: "")
        conductorHUDMenuItem.target = self
        conductorHUDMenuItem.state = store.conductorHUDEnabled ? .on : .off
        conductorHUDMenuItem.toolTip = "Sort the HUD by the Conductor's ranking and hide sessions it marked as still running"
        agentDisplayMenu.addItem(conductorHUDMenuItem)

        prominentStateChangesMenuItem = NSMenuItem(title: "Prominent State Changes", action: #selector(toggleProminentStateChanges), keyEquivalent: "")
        prominentStateChangesMenuItem.target = self
        prominentStateChangesMenuItem.state = themeConfig.prominentStateChangesDisabled ? .off : .on
        agentDisplayMenu.addItem(prominentStateChangesMenuItem)

        hoverToExpandMenuItem = NSMenuItem(title: "Hover to Expand", action: #selector(toggleHoverToExpand), keyEquivalent: "")
        hoverToExpandMenuItem.target = self
        hoverToExpandMenuItem.state = themeConfig.hoverToExpandDisabled ? .off : .on
        agentDisplayMenu.addItem(hoverToExpandMenuItem)

        agentDisplayMenu.addItem(.separator())

        let idleSubmenu = NSMenu()
        for (title, seconds) in Self.idleOptions {
            let item = NSMenuItem(title: title, action: #selector(setIdleThreshold(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = seconds
            item.state = AgentStaleness.idleThreshold == Int64(seconds) ? .on : .off
            idleSubmenu.addItem(item)
        }
        let idleMenuItem = NSMenuItem(title: "Idle After", action: nil, keyEquivalent: "")
        idleMenuItem.submenu = idleSubmenu
        agentDisplayMenu.addItem(idleMenuItem)

        agentDisplayMenu.addItem(.separator())

        let appIconSubmenu = NSMenu()
        for option in AppIconVisibility.allCases {
            let item = NSMenuItem(title: option.menuTitle, action: #selector(setAppIconVisibility(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = store.appIconVisibility == option ? .on : .off
            appIconSubmenu.addItem(item)
        }
        let appIconMenuItem = NSMenuItem(title: "Show App Icons", action: nil, keyEquivalent: "")
        appIconMenuItem.submenu = appIconSubmenu
        agentDisplayMenu.addItem(appIconMenuItem)

        agentDisplayMenu.addItem(.separator())

        let themeSettingsItem = NSMenuItem(title: "Themes\u{2026}", action: #selector(openThemeSettings), keyEquivalent: "")
        themeSettingsItem.target = self
        agentDisplayMenu.addItem(themeSettingsItem)

        let agentDisplayMenuItem = NSMenuItem(title: "Blob Settings", action: nil, keyEquivalent: "")
        agentDisplayMenuItem.submenu = agentDisplayMenu
        menu.addItem(agentDisplayMenuItem)

        let screenMenu = NSMenu()
        for option in ScreenPlacement.allCases {
            let item = NSMenuItem(title: option.menuTitle, action: #selector(setScreenPlacement(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = store.screenPlacement == option ? .on : .off
            screenMenu.addItem(item)
        }
        let screenMenuItem = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        screenMenuItem.submenu = screenMenu
        menu.addItem(screenMenuItem)

        menu.addItem(.separator())

        let boardItem = NSMenuItem(title: "Open Blob Board", action: #selector(openBoard), keyEquivalent: "")
        boardItem.target = self
        menu.addItem(boardItem)

        let boardAutoCloseItem = NSMenuItem(title: "Close Board After Deep Link", action: #selector(toggleBoardAutoClose(_:)), keyEquivalent: "")
        boardAutoCloseItem.target = self
        boardAutoCloseItem.state = boardController.viewModel.closesAfterDeepLink ? .on : .off
        menu.addItem(boardAutoCloseItem)

        menu.addItem(.separator())

        let alertSettingsItem = NSMenuItem(title: "Alert Settings\u{2026}", action: #selector(openAlertSettings), keyEquivalent: "")
        alertSettingsItem.target = self
        menu.addItem(alertSettingsItem)

        #if DEBUG
        let remoteSettingsItem = NSMenuItem(title: "Remote Control\u{2026}", action: #selector(openRemoteSettingsAction), keyEquivalent: "")
        remoteSettingsItem.target = self
        menu.addItem(remoteSettingsItem)
        #endif

        menu.addItem(.separator())

        hotkeyConfig = HotkeyConfig.load()
        hotkeyMenuItem = NSMenuItem(title: "Hotkey: \(hotkeyConfig.displayString)", action: nil, keyEquivalent: "")
        hotkeyMenuItem.isEnabled = false
        menu.addItem(hotkeyMenuItem)

        let changeHotkeyItem = NSMenuItem(title: "Change Hotkey\u{2026}", action: #selector(openHotkeySettings), keyEquivalent: "")
        changeHotkeyItem.target = self
        menu.addItem(changeHotkeyItem)

        boardHotkeyConfig = HotkeyConfig.load(prefix: HotkeyConfig.boardPrefix, fallback: .boardDefault)
        boardHotkeyMenuItem = NSMenuItem(title: "Board Hotkey: \(boardHotkeyConfig.displayString)", action: nil, keyEquivalent: "")
        boardHotkeyMenuItem.isEnabled = false
        menu.addItem(boardHotkeyMenuItem)

        let changeBoardHotkeyItem = NSMenuItem(title: "Change Board Hotkey\u{2026}", action: #selector(openBoardHotkeySettings), keyEquivalent: "")
        changeBoardHotkeyItem.target = self
        menu.addItem(changeBoardHotkeyItem)

        menu.addItem(.separator())

        #if DEBUG
        debugMenuItem = NSMenuItem(title: "Debug Mode", action: #selector(toggleDebug), keyEquivalent: "d")
        debugMenuItem.target = self
        debugMenuItem.state = DebugLog.shared.isEnabled ? .on : .off
        menu.addItem(debugMenuItem)

        viewLogMenuItem = NSMenuItem(title: "Open Debug Log", action: #selector(openDebugLog), keyEquivalent: "")
        viewLogMenuItem.target = self
        viewLogMenuItem.isHidden = !DebugLog.shared.isEnabled
        menu.addItem(viewLogMenuItem)

        clearLogMenuItem = NSMenuItem(title: "Clear Debug Log", action: #selector(clearDebugLog), keyEquivalent: "")
        clearLogMenuItem.target = self
        clearLogMenuItem.isHidden = !DebugLog.shared.isEnabled
        menu.addItem(clearLogMenuItem)

        let hookLogsSubmenu = NSMenu()
        hookLogsSubmenu.delegate = self
        hookLogsMenuItem = NSMenuItem(title: "Hook Logs", action: nil, keyEquivalent: "")
        hookLogsMenuItem.submenu = hookLogsSubmenu
        hookLogsMenuItem.isHidden = !DebugLog.shared.isEnabled
        menu.addItem(hookLogsMenuItem)
        #endif

        let reinstallItem = NSMenuItem(title: "Reinstall Claude Code Hooks", action: #selector(reinstallHooks), keyEquivalent: "")
        reinstallItem.target = self
        menu.addItem(reinstallItem)

        let addLocationItem = NSMenuItem(title: "Add Claude Config Location…", action: #selector(addHookConfigLocation), keyEquivalent: "")
        addLocationItem.target = self
        menu.addItem(addLocationItem)

        let openCodeItem = NSMenuItem(title: "Reinstall OpenCode Plugin", action: #selector(installOpenCodePlugin), keyEquivalent: "")
        openCodeItem.target = self
        menu.addItem(openCodeItem)

        menu.addItem(.separator())

        let uninstallItem = NSMenuItem(title: "Uninstall Hooks & Quit", action: #selector(uninstallAndQuit), keyEquivalent: "")
        uninstallItem.target = self
        menu.addItem(uninstallItem)

        statusItem.menu = menu

        // Always reinstall hooks in debug builds so dev changes take effect
        #if DEBUG
        HookInstaller.installAll()
        #endif

        // First launch: confirm and install hooks
        if !UserDefaults.standard.bool(forKey: "hooksInstalled") {
            let confirm = NSAlert()
            confirm.messageText = "Set up ClaudeBlobs?"
            confirm.informativeText = "This will install hooks for any detected coding agents (Claude Code, OpenCode). You can uninstall later from the menu bar icon."
            confirm.addButton(withTitle: "Continue")
            confirm.addButton(withTitle: "Quit")

            if confirm.runModal() == .alertSecondButtonReturn {
                NSApp.terminate(nil)
                return
            }

            var claudeOk = false
            var openCodeOk = false

            do {
                try HookInstaller().install()
                HookInstaller.installAll()
                try FileManager.default.createDirectory(
                    at: AgentProvider.claudeCode.statusDirectory,
                    withIntermediateDirectories: true
                )
                claudeOk = true
            } catch {}

            do {
                try OpenCodeInstaller().install()
                openCodeOk = true
            } catch {}

            if claudeOk || openCodeOk {
                UserDefaults.standard.set(true, forKey: "hooksInstalled")
                UserDefaults.standard.set(claudeOk, forKey: "claudeHooksInstalled")
                UserDefaults.standard.set(openCodeOk, forKey: "openCodeHooksInstalled")
            } else {
                let alert = NSAlert()
                alert.messageText = "Failed to install ClaudeBlobs integrations"
                alert.informativeText = "Neither Claude Code nor OpenCode could be set up. Make sure at least one is installed."
                alert.runModal()
            }
        }

        // On subsequent launches, offer to install for a newly detected app
        if UserDefaults.standard.bool(forKey: "hooksInstalled") {
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser

            if !UserDefaults.standard.bool(forKey: "claudeHooksInstalled") &&
                fm.fileExists(atPath: home.appendingPathComponent(".claude").path) {
                let alert = NSAlert()
                alert.messageText = "Claude Code detected"
                alert.informativeText = "Would you like to install ClaudeBlobs hooks for Claude Code?"
                alert.addButton(withTitle: "Install")
                alert.addButton(withTitle: "Not Now")
                if alert.runModal() == .alertFirstButtonReturn {
                    do {
                        try HookInstaller().install()
                        HookInstaller.installAll()
                        try fm.createDirectory(
                            at: AgentProvider.claudeCode.statusDirectory,
                            withIntermediateDirectories: true
                        )
                        UserDefaults.standard.set(true, forKey: "claudeHooksInstalled")
                    } catch {}
                }
            }

            if !UserDefaults.standard.bool(forKey: "openCodeHooksInstalled") &&
                fm.fileExists(atPath: home.appendingPathComponent(".config/opencode").path) {
                let alert = NSAlert()
                alert.messageText = "OpenCode detected"
                alert.informativeText = "Would you like to install the ClaudeBlobs plugin for OpenCode?"
                alert.addButton(withTitle: "Install")
                alert.addButton(withTitle: "Not Now")
                if alert.runModal() == .alertFirstButtonReturn {
                    do {
                        try OpenCodeInstaller().install()
                        UserDefaults.standard.set(true, forKey: "openCodeHooksInstalled")
                    } catch {}
                }
            }

            // Silently update existing installations (e.g. new hook paths after app update)
            if UserDefaults.standard.bool(forKey: "claudeHooksInstalled") {
                HookInstaller.installAll()
            }
            if UserDefaults.standard.bool(forKey: "openCodeHooksInstalled") {
                try? OpenCodeInstaller().install()
            }
        }

        // Register as login item (skip in debug builds)
        #if !DEBUG
        // Register as login item
        try? SMAppService.mainApp.register()
        #endif

        // Register global hotkey ⌃⌥A via Carbon (no Accessibility permission needed)
        registerGlobalHotkey()

        // Global monitor for 1-9 and Escape when picker is open (needs Accessibility)
        // Also register local monitor as fallback when our app is active
        globalHotkeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handlePickerKeyEvent(event)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handlePickerKeyEvent(event) ? nil : event
        }

        // Set dock/app icon programmatically
        NSApp.applicationIconImage = AppIcon.create(size: 512)

        DebugLog.shared.syncDebugFlagOnLaunch()
        DebugLog.shared.log("App launched. Debug mode is ON.")
    }

    private func registerGlobalHotkey() {
        // Unregister previous hotkey if re-registering
        if let existing = hotkeyRef {
            UnregisterEventHotKey(existing)
            hotkeyRef = nil
        }

        let config = hotkeyConfig ?? .default

        // Install the Carbon event handler only once
        if !eventHandlerInstalled {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
                )
                let id = hotKeyID.id
                DispatchQueue.main.async {
                    if id == AppDelegate.boardHotkeyId {
                        delegate.toggleBoard()
                    } else {
                        delegate.togglePicker()
                    }
                }
                return noErr
            }, 1, &eventType, selfPtr, nil)
            eventHandlerInstalled = true
        }

        var hotKeyID = EventHotKeyID()
        hotKeyID.signature = OSType(0x48554430) // "HUD0"
        hotKeyID.id = 1

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(config.keyCode, config.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotkeyRef = ref
            DebugLog.shared.log("Registered global hotkey \(config.displayString)")
        } else {
            DebugLog.shared.log("Failed to register global hotkey: \(status)")
        }

        registerBoardHotkey()
    }

    private static let boardHotkeyId: UInt32 = 2

    /// Shares the Carbon handler from `registerGlobalHotkey`; dispatch is by hotkey id.
    private func registerBoardHotkey() {
        if let existing = boardHotkeyRef {
            UnregisterEventHotKey(existing)
            boardHotkeyRef = nil
        }
        let config = boardHotkeyConfig ?? .boardDefault
        var hotKeyID = EventHotKeyID()
        hotKeyID.signature = OSType(0x48554430) // "HUD0"
        hotKeyID.id = Self.boardHotkeyId

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(config.keyCode, config.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            boardHotkeyRef = ref
            DebugLog.shared.log("Registered board hotkey \(config.displayString)")
        } else {
            DebugLog.shared.log("Failed to register board hotkey: \(status)")
        }
    }

    private func toggleBoard() {
        if expansionState.isKeyboardExpanded {
            closePicker()
        }
        boardController.open()
    }

    @objc private func toggleBoardAutoClose(_ sender: NSMenuItem) {
        boardController.viewModel.closesAfterDeepLink.toggle()
        sender.state = boardController.viewModel.closesAfterDeepLink ? .on : .off
    }

    @objc private func openBoard() {
        if expansionState.isKeyboardExpanded {
            closePicker()
        }
        boardController.open()
    }

    private func togglePicker() {
        if expansionState.isKeyboardExpanded {
            closePicker()
        } else {
            guard !store.agents.isEmpty else { return }
            // Remember the currently focused app so we can restore it
            previousApp = NSWorkspace.shared.frontmostApplication
            if let keyPanel = panels.first {
                keyPanel.orderFront(nil)
                keyPanel.makeKey()
            }
            NSApp.activate(ignoringOtherApps: true)
            expansionState.toggle(agentCount: store.agents.count)
        }
    }

    /// Applies the HUD duration picker's choice: unlink from the
    /// orchestrator or snooze, depending on why the picker opened.
    private func applyDurationPicker(to agent: Agent, _ duration: SnoozeDuration) {
        if expansionState.snoozeIsUnlink {
            store.stopOrchestrating(agent, for: duration)
        } else {
            store.snooze(agent, for: duration)
        }
        expansionState.clearSnooze()
    }

    /// Applies one row of the HUD tag filter popover. Rows are the tags in
    /// order, then "Untagged", then "Show all". See `TagFilterPopover`.
    private func applyTagFilterRow(_ row: Int) {
        let tags = tagStore.tags
        expansionState.tagFilterIndex = row
        if row < tags.count {
            tagStore.toggleHUDFilter(tagId: tags[row].id)
        } else if row == tags.count {
            tagStore.toggleHUDUntaggedFilter()
        } else {
            tagStore.clearHUDFilter()
        }
    }

    /// Closes the agent picker. `restoreFocus` should be false when the caller
    /// is about to deep-link to a specific agent right after — otherwise
    /// restoring the app that was frontmost before the picker opened races
    /// the deep link's own activation of the agent's terminal, and can win,
    /// leaving the wrong app in front even though the deep link "succeeded".
    private func closePicker(restoreFocus: Bool = true) {
        expansionState.collapse()
        if restoreFocus {
            previousApp?.activate()
        }
        previousApp = nil
    }

    /// Tear down existing panels and create one per target screen.
    private func rebuildPanels() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()

        let contentView = HUDContentView(store: store, expansionState: expansionState, ntfyScheduler: ntfyScheduler, themeConfig: themeConfig, tagStore: tagStore) { agent in
            DebugLog.shared.log("Agent clicked: \(agent.sessionId)")
            DeepLinker.open(agent)
        }

        for screen in screensForPlacement() {
            let panel = HUDPanel()
            panel.positionAtTop(of: screen)
            let view = contentView.environment(\.notchInset, panel.notchInset)
            panel.contentView = NSHostingView(rootView: view)
            if !store.agents.isEmpty {
                panel.orderFront(nil)
            }
            panels.append(panel)
        }
    }

    private func screensForPlacement() -> [NSScreen] {
        let screens = NSScreen.screens
        switch store.screenPlacement {
        case .allDisplays:
            return screens
        case .primaryOnly:
            return screens.first.map { [$0] } ?? []
        case .allExceptPrimary:
            return Array(screens.dropFirst())
        }
    }

    /// Handle Tab, Shift+Tab, Enter, and Escape when picker is open. Returns true if handled.
    @discardableResult
    private func handlePickerKeyEvent(_ event: NSEvent) -> Bool {
        guard expansionState.isKeyboardExpanded else { return false }
        // Let all key events pass through to the text field while renaming
        if expansionState.isRenaming { return false }

        // When permission popover is showing, handle number keys and Escape
        if let agent = expansionState.permissionAgent, !expansionState.permissionOptions.isEmpty {
            // Escape — close popover (not the whole picker)
            if event.keyCode == 53 {
                DispatchQueue.main.async { self.expansionState.clearPermission() }
                return true
            }
            let optionCount = expansionState.permissionOptions.count
            // Number keys — select permission option or "Go to Agent"
            if let chars = event.characters, let digit = chars.first, digit.isNumber,
               let num = Int(String(digit)), num >= 1, num <= optionCount + 1 {
                if num <= optionCount {
                    // Permission option
                    let optionIndex = num - 1
                    DispatchQueue.main.async { self.expansionState.clearPermission() }
                    Task.detached {
                        let result = try await CommandExecutor.execute(
                            command: .selectOption, agent: agent, text: nil, optionIndex: optionIndex
                        )
                        if !result.success {
                            DebugLog.shared.log("Permission option failed: \(result.error ?? "unknown")")
                        }
                    }
                } else {
                    // Go to Agent (last numbered option)
                    DispatchQueue.main.async {
                        self.expansionState.clearPermission()
                        self.closePicker(restoreFocus: false)
                        DeepLinker.open(agent)
                    }
                }
                return true
            }
            // Consume all other keys while popover is open
            return true
        }

        // When status-override popover is showing, handle 1/2/3 and Escape
        if let target = expansionState.statusOverrideAgent {
            // Escape — close popover only
            if event.keyCode == 53 {
                DispatchQueue.main.async { self.expansionState.clearStatusOverride() }
                return true
            }
            // Re-fetch the current agent so we capture an up-to-date status anchor.
            let liveAgent = store.agents.first(where: { $0.id == target.id }) ?? target
            if let chars = event.characters, let first = chars.first {
                switch first {
                case "1":
                    DispatchQueue.main.async {
                        self.store.setStatusOverride(.waiting, for: liveAgent)
                        self.expansionState.clearStatusOverride()
                    }
                    return true
                case "2":
                    DispatchQueue.main.async {
                        self.store.setStatusOverride(.starting, for: liveAgent)
                        self.expansionState.clearStatusOverride()
                    }
                    return true
                case "3":
                    DispatchQueue.main.async {
                        self.store.setStatusOverride(.working, for: liveAgent)
                        self.expansionState.clearStatusOverride()
                    }
                    return true
                case "4":
                    if self.store.snoozedSessionIds.contains(liveAgent.id) {
                        DispatchQueue.main.async {
                            self.store.unsnooze(liveAgent)
                            self.expansionState.clearStatusOverride()
                        }
                        return true
                    }
                default: break
                }
            }
            // Consume all other keys while popover is open
            return true
        }

        // When the snooze-duration popover is showing, handle arrows, Enter, 1-6, and Escape
        if let target = expansionState.snoozeAgent {
            // Escape — close popover only
            if event.keyCode == 53 {
                DispatchQueue.main.async { self.expansionState.clearSnooze() }
                return true
            }
            let liveAgent = store.agents.first(where: { $0.id == target.id }) ?? target
            let optionCount = SnoozeDuration.allCases.count
            // Up/Down arrows — move highlighted option
            if event.keyCode == 126 {
                DispatchQueue.main.async {
                    self.expansionState.snoozeIndex = max(0, self.expansionState.snoozeIndex - 1)
                }
                return true
            }
            if event.keyCode == 125 {
                DispatchQueue.main.async {
                    self.expansionState.snoozeIndex = min(optionCount - 1, self.expansionState.snoozeIndex + 1)
                }
                return true
            }
            // Enter — confirm the highlighted option
            if event.keyCode == 36 {
                let duration = SnoozeDuration.allCases[expansionState.snoozeIndex]
                DispatchQueue.main.async { self.applyDurationPicker(to: liveAgent, duration) }
                return true
            }
            if let chars = event.characters, let digit = chars.first, digit.isNumber,
               let num = Int(String(digit)), num >= 1, num <= optionCount {
                let duration = SnoozeDuration.allCases[num - 1]
                DispatchQueue.main.async { self.applyDurationPicker(to: liveAgent, duration) }
                return true
            }
            // Consume all other keys while popover is open
            return true
        }

        // When the tag filter popover is showing, handle arrows, Enter/Space,
        // 1-9, N, 0, T, and Escape. The popover stays open after each toggle.
        if expansionState.isShowingTagFilter {
            if event.keyCode == 53 || event.keyCode == 17 { // Escape, T
                DispatchQueue.main.async { self.expansionState.clearTagFilter() }
                return true
            }
            let tags = tagStore.tags
            let rowCount = TagFilterPopover.rowCount(tagCount: tags.count)
            if event.keyCode == 126 { // Up
                DispatchQueue.main.async {
                    self.expansionState.tagFilterIndex = max(0, self.expansionState.tagFilterIndex - 1)
                }
                return true
            }
            if event.keyCode == 125 { // Down
                DispatchQueue.main.async {
                    self.expansionState.tagFilterIndex = min(rowCount - 1, self.expansionState.tagFilterIndex + 1)
                }
                return true
            }
            if event.keyCode == 36 || event.keyCode == 49 { // Enter, Space
                let row = expansionState.tagFilterIndex
                DispatchQueue.main.async { self.applyTagFilterRow(row) }
                return true
            }
            if event.keyCode == 45 { // N
                DispatchQueue.main.async { self.applyTagFilterRow(tags.count) }
                return true
            }
            if let chars = event.characters, let digit = chars.first, digit.isNumber,
               let num = Int(String(digit)) {
                if num == 0 {
                    DispatchQueue.main.async { self.applyTagFilterRow(tags.count + 1) }
                } else if num <= min(tags.count, 9) {
                    DispatchQueue.main.async { self.applyTagFilterRow(num - 1) }
                }
                return true
            }
            // Consume all other keys while popover is open
            return true
        }

        let agentCount = min(store.sortedTopLevelAgents.count, 9)

        // Escape — close picker
        if event.keyCode == 53 {
            DispatchQueue.main.async { self.closePicker() }
            return true
        }

        // Tab / Shift+Tab — cycle selection
        if event.keyCode == 48 { // Tab
            DispatchQueue.main.async {
                if event.modifierFlags.contains(.shift) {
                    self.expansionState.cycleBackward(agentCount: agentCount)
                } else {
                    self.expansionState.cycleForward(agentCount: agentCount)
                }
            }
            return true
        }

        // Left arrow — cycle backward
        if event.keyCode == 123 {
            DispatchQueue.main.async {
                self.expansionState.cycleBackward(agentCount: agentCount)
            }
            return true
        }

        // Right arrow — cycle forward
        if event.keyCode == 124 {
            DispatchQueue.main.async {
                self.expansionState.cycleForward(agentCount: agentCount)
            }
            return true
        }

        // Shift+Enter — show permission options for selected agent
        if event.keyCode == 36 && event.modifierFlags.contains(.shift) {
            let index = expansionState.selectedIndex
            let agents = store.sortedTopLevelAgents
            if index < agents.count {
                let agent = agents[index]
                guard agent.status == .permission, agent.isCmuxSession else {
                    // Not eligible — fall through to deep-link
                    DispatchQueue.main.async {
                        self.closePicker(restoreFocus: false)
                        DeepLinker.open(agent)
                    }
                    return true
                }
                DispatchQueue.main.async {
                    self.expansionState.isLoadingPermission = true
                    self.expansionState.permissionAgent = agent
                }
                Task.detached {
                    let surface = agent.cmuxSurface!
                    let socketPath = agent.cmuxSocketPath ?? "/tmp/cmux.sock"
                    let screen = CommandExecutor.readScreen(
                        surface: surface, workspace: agent.cmuxWorkspace, socketPath: socketPath
                    )
                    let options = screen.map { CommandExecutor.parsePermissionOptions(from: $0) } ?? []
                    await MainActor.run {
                        if options.isEmpty {
                            self.expansionState.clearPermission()
                            self.closePicker(restoreFocus: false)
                            DeepLinker.open(agent)
                        } else {
                            self.expansionState.showPermission(for: agent, options: options)
                        }
                    }
                }
            }
            return true
        }

        // Enter — open selected agent
        if event.keyCode == 36 {
            let index = expansionState.selectedIndex
            let agents = store.sortedTopLevelAgents
            if index < agents.count {
                DispatchQueue.main.async {
                    DebugLog.shared.log("Hotkey select agent \(index): \(agents[index].sessionId)")
                    self.closePicker(restoreFocus: false)
                    DeepLinker.open(agents[index])
                }
            }
            return true
        }

        // R — rename selected agent
        if event.keyCode == 15 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            let index = expansionState.selectedIndex
            let agents = store.sortedTopLevelAgents
            if index < agents.count {
                let agent = agents[index]
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .renameSelectedAgent, object: agent.sessionId)
                }
            }
            return true
        }

        // E — open status override popover for selected agent
        if event.keyCode == 14 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            let index = expansionState.selectedIndex
            let agents = store.sortedTopLevelAgents
            if index < agents.count {
                let agent = agents[index]
                DispatchQueue.main.async {
                    if self.expansionState.statusOverrideAgent?.id == agent.id {
                        self.expansionState.clearStatusOverride()
                    } else {
                        self.expansionState.showStatusOverride(for: agent)
                    }
                }
            }
            return true
        }

        // T — open the tag filter popover
        if event.keyCode == 17 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            DispatchQueue.main.async { self.expansionState.showTagFilter() }
            return true
        }

        // Delete/Backspace — ask for a snooze duration, or dismiss if already snoozed
        if event.keyCode == 51 {
            let index = expansionState.selectedIndex
            let agents = store.sortedTopLevelAgents
            if index < agents.count {
                let agent = agents[index]
                DispatchQueue.main.async {
                    if self.store.snoozedSessionIds.contains(agent.id) {
                        DebugLog.shared.log("Hotkey dismiss agent \(index): \(agent.sessionId)")
                        self.store.dismiss(agent)
                    } else {
                        DebugLog.shared.log("Hotkey show snooze picker for agent \(index): \(agent.sessionId)")
                        self.expansionState.showSnooze(for: agent)
                    }
                }
            }
            return true
        }

        return false
    }

    @objc private func openAlertSettings() {
        if let existing = settingsWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = AlertSettingsView(
            ntfyConfig: ntfyConfig,
            soundConfig: soundConfig,
            soundPlayer: soundPlayer,
            ntfyScheduler: ntfyScheduler
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Alert Settings"
        window.contentView = NSHostingView(rootView: view)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }

    #if DEBUG
    @objc private func openRemoteSettingsAction() { openRemoteSettings() }

    func openRemoteSettings() {
        guard let remoteServer else { return }
        if let existing = remoteWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = RemoteSettingsView(server: remoteServer)
        let hostingView = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.title = "Remote Control"
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        remoteWindow = window
    }
    #endif

    @objc private func openThemeSettings() {
        if let existing = themeWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Themes"
        let hosting = NSHostingView(rootView: ThemeSettingsView(config: themeConfig))
        window.contentView = hosting
        window.setContentSize(hosting.fittingSize)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        themeWindow = window
    }

    @objc private func openHotkeySettings() {
        if let existing = hotkeyWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = HotkeyRecorderView(config: Binding(
            get: { [weak self] in self?.hotkeyConfig ?? .default },
            set: { [weak self] newValue in self?.hotkeyConfig = newValue }
        )) { [weak self] in
            guard let self else { return }
            self.hotkeyMenuItem.title = "Hotkey: \(self.hotkeyConfig.displayString)"
            self.registerGlobalHotkey()
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 60),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Change Hotkey"
        window.contentView = NSHostingView(rootView: view.padding())
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        hotkeyWindow = window
    }

    @objc private func openBoardHotkeySettings() {
        if let existing = boardHotkeyWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = HotkeyRecorderView(config: Binding(
            get: { [weak self] in self?.boardHotkeyConfig ?? .boardDefault },
            set: { [weak self] newValue in self?.boardHotkeyConfig = newValue }
        ), savePrefix: HotkeyConfig.boardPrefix) { [weak self] in
            guard let self else { return }
            self.boardHotkeyMenuItem.title = "Board Hotkey: \(self.boardHotkeyConfig.displayString)"
            self.registerBoardHotkey()
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 60),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Change Board Hotkey"
        window.contentView = NSHostingView(rootView: view.padding())
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        boardHotkeyWindow = window
    }

    @objc private func toggleHideWhileCollapsed() {
        store.hideWhileCollapsed.toggle()
        hideWhileCollapsedMenuItem.state = store.hideWhileCollapsed ? .on : .off
    }

    @objc private func clearAgents() {
        store.dismissAll()
    }

    @objc private func toggleHideWorking() {
        store.hideWorkingAgents.toggle()
        hideWorkingMenuItem.state = store.hideWorkingAgents ? .on : .off
    }

    @objc private func toggleHideIdle() {
        store.hideIdleAgents.toggle()
        UserDefaults.standard.set(store.hideIdleAgents, forKey: "hideIdleAgents")
        hideIdleMenuItem.state = store.hideIdleAgents ? .on : .off
    }

    @objc private func toggleSortByPriority() {
        store.sortByPriority.toggle()
        sortByPriorityMenuItem.state = store.sortByPriority ? .on : .off
    }

    @objc private func toggleConductorHUD() {
        store.conductorHUDEnabled.toggle()
        conductorHUDMenuItem.state = store.conductorHUDEnabled ? .on : .off
    }

    @objc private func toggleProminentStateChanges() {
        themeConfig.prominentStateChangesDisabled.toggle()
        prominentStateChangesMenuItem.state = themeConfig.prominentStateChangesDisabled ? .off : .on
    }

    @objc private func toggleHoverToExpand() {
        themeConfig.hoverToExpandDisabled.toggle()
        hoverToExpandMenuItem.state = themeConfig.hoverToExpandDisabled ? .off : .on
    }

    private static let idleOptions: [(String, Int)] = [
        ("5 Minutes", 300),
        ("10 Minutes", 600),
        ("20 Minutes", 1200),
        ("30 Minutes", 1800),
        ("1 Hour", 3600),
        ("2 Hours", 7200),
    ]

    @objc private func setIdleThreshold(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Int else { return }
        UserDefaults.standard.set(seconds, forKey: "idleThresholdSeconds")
        if let menu = sender.menu {
            for item in menu.items { item.state = .off }
        }
        sender.state = .on
    }

    @objc private func setAppIconVisibility(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let option = AppIconVisibility(rawValue: raw) else { return }
        store.appIconVisibility = option
        // Update checkmarks in the submenu
        if let submenu = sender.menu {
            for item in submenu.items {
                item.state = item.representedObject as? String == raw ? .on : .off
            }
        }
    }

    @objc private func setScreenPlacement(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let option = ScreenPlacement(rawValue: raw) else { return }
        store.screenPlacement = option
        if let submenu = sender.menu {
            for item in submenu.items {
                item.state = item.representedObject as? String == raw ? .on : .off
            }
        }
    }

    #if DEBUG
    @objc private func toggleDebug() {
        DebugLog.shared.isEnabled.toggle()
        let enabled = DebugLog.shared.isEnabled
        debugMenuItem.state = enabled ? .on : .off
        viewLogMenuItem.isHidden = !enabled
        clearLogMenuItem.isHidden = !enabled
        hookLogsMenuItem.isHidden = !enabled
        if !enabled {
            DebugLog.shared.clearHookLogs()
        }
        DebugLog.shared.log("Debug mode toggled ON")
    }

    @objc private func openDebugLog() {
        let logPath = NSHomeDirectory() + "/Library/Logs/ClaudeBlobs/debug.log"
        if FileManager.default.fileExists(atPath: logPath) {
            NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
        } else {
            let alert = NSAlert()
            alert.messageText = "No debug log found"
            alert.informativeText = "Enable debug mode and interact with the HUD to generate log entries."
            alert.runModal()
        }
    }

    @objc private func clearDebugLog() {
        DebugLog.shared.clear()
    }

    @objc private func openHookLogFile(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func clearAllHookLogs() {
        DebugLog.shared.clearHookLogs()
    }
    #endif

    @objc private func reinstallHooks() {
        do {
            try HookInstaller().install()
            UserDefaults.standard.set(true, forKey: "claudeHooksInstalled")
            let failures = HookInstaller.installAll()
            let alert = NSAlert()
            alert.messageText = "Claude Code hooks reinstalled"
            if !failures.isEmpty {
                let paths = failures.map { $0.0.path }.joined(separator: "\n")
                alert.informativeText = "Failed for:\n\(paths)"
            }
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Failed to reinstall hooks"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func addHookConfigLocation() {
        let alert = NSAlert()
        alert.messageText = "Add Claude Code config location"
        alert.informativeText = "Enter the path to a settings.json file (e.g. for a second CLAUDE_CONFIG_DIR profile). ClaudeBlobs hooks will be installed there too."
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        input.placeholderString = "~/.claude-neighbor/settings.json"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let raw = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        let path = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        do {
            try HookConfigLocations().addExtraSettingsPath(path)
            try HookInstaller(settingsPath: path).install()
            let confirm = NSAlert()
            confirm.messageText = "Config location added"
            confirm.informativeText = "ClaudeBlobs hooks installed at \(path.path)."
            confirm.runModal()
        } catch {
            let failAlert = NSAlert()
            failAlert.messageText = "Failed to add config location"
            failAlert.informativeText = error.localizedDescription
            failAlert.runModal()
        }
    }

    @objc private func installOpenCodePlugin() {
        do {
            try OpenCodeInstaller().install()
            UserDefaults.standard.set(true, forKey: "openCodeHooksInstalled")
            let alert = NSAlert()
            alert.messageText = "OpenCode plugin reinstalled"
            alert.informativeText = "ClaudeBlobs will now track your OpenCode sessions. Restart OpenCode if it is already running."
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Failed to reinstall OpenCode plugin"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func uninstallAndQuit() {
        let alert = NSAlert()
        alert.messageText = "Uninstall ClaudeBlobs?"
        alert.informativeText = "This will remove Claude Code hooks, uninstall the OpenCode plugin, and delete status files."
        alert.addButton(withTitle: "Uninstall & Quit")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            try? Uninstaller().uninstall()
            UserDefaults.standard.removeObject(forKey: "hooksInstalled")
            UserDefaults.standard.removeObject(forKey: "claudeHooksInstalled")
            UserDefaults.standard.removeObject(forKey: "openCodeHooksInstalled")
            NSApp.terminate(nil)
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        historyStore?.save()
        #if DEBUG
        remoteServer?.stop()
        #endif
        #if DEBUG
        DebugLog.shared.clearHookLogs()
        #endif
    }

    #if DEBUG
    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu == hookLogsMenuItem?.submenu else { return }
        menu.removeAllItems()

        let sessionIds = DebugLog.shared.hookLogSessionIds()
        if sessionIds.isEmpty {
            let empty = NSMenuItem(title: "No hook logs", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }

        for sid in sessionIds {
            let agent = store.agents.first { $0.sessionId == sid }
            let dirName = agent?.cwd.map { ($0 as NSString).lastPathComponent } ?? nil
            let shortSid = String(sid.prefix(8))
            let title = dirName.map { "\($0) (\(shortSid)\u{2026})" } ?? "\(shortSid)\u{2026}"

            let item = NSMenuItem(title: title, action: #selector(openHookLogFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = DebugLog.shared.hookLogPath(for: sid)
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let clearItem = NSMenuItem(title: "Clear All Hook Logs", action: #selector(clearAllHookLogs), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)
    }
    #endif
}
