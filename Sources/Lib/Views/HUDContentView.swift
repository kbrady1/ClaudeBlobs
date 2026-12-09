import SwiftUI

private struct NotchInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var notchInset: CGFloat {
        get { self[NotchInsetKey.self] }
        set { self[NotchInsetKey.self] = newValue }
    }
}

/// Bridges keyboard-driven expand/collapse from AppDelegate into SwiftUI.
final class HUDExpansionState: ObservableObject {
    @Published var isKeyboardExpanded = false
    @Published var selectedIndex: Int = 0
    /// Number of card rows the expanded view is currently showing. The panel
    /// observes this to grow/shrink its height when overflow rows are revealed.
    @Published var expandedRowCount: Int = 1
    @Published var isRenaming = false
    @Published var permissionAgent: Agent?
    @Published var permissionOptions: [String] = []
    @Published var isLoadingPermission = false
    @Published var statusOverrideAgent: Agent?
    @Published var snoozeAgent: Agent?
    @Published var snoozeIndex: Int = 0
    /// True when the duration picker unlinks `snoozeAgent` from its
    /// orchestrator instead of snoozing it.
    @Published var snoozeIsUnlink = false
    @Published var isShowingTagFilter = false
    @Published var tagFilterIndex: Int = 0

    var isShowingPermission: Bool { permissionAgent != nil }
    var isShowingStatusOverride: Bool { statusOverrideAgent != nil }
    var isShowingSnooze: Bool { snoozeAgent != nil }

    func showPermission(for agent: Agent, options: [String]) {
        permissionAgent = agent
        permissionOptions = options
        isLoadingPermission = false
    }

    func clearPermission() {
        permissionAgent = nil
        permissionOptions = []
        isLoadingPermission = false
    }

    func showStatusOverride(for agent: Agent) {
        statusOverrideAgent = agent
    }

    func clearStatusOverride() {
        statusOverrideAgent = nil
    }

    func showSnooze(for agent: Agent) {
        snoozeAgent = agent
        snoozeIndex = 0
        snoozeIsUnlink = false
    }

    func showUnlink(for agent: Agent) {
        snoozeAgent = agent
        snoozeIndex = 0
        snoozeIsUnlink = true
    }

    func clearSnooze() {
        snoozeAgent = nil
        snoozeIsUnlink = false
    }

    func showTagFilter() {
        tagFilterIndex = 0
        isShowingTagFilter = true
    }

    func clearTagFilter() {
        isShowingTagFilter = false
    }

    func toggle(agentCount: Int) {
        withAnimation(.spring(duration: 0.35, bounce: 0.1)) {
            isKeyboardExpanded.toggle()
        }
        if isKeyboardExpanded {
            selectedIndex = 0
        }
    }

    func collapse() {
        guard isKeyboardExpanded else { return }
        isShowingTagFilter = false
        withAnimation(.spring(duration: 0.35, bounce: 0.1)) {
            isKeyboardExpanded = false
        }
        selectedIndex = 0
    }

    func cycleForward(agentCount: Int) {
        guard agentCount > 0 else { return }
        selectedIndex = (selectedIndex + 1) % agentCount
    }

    func cycleBackward(agentCount: Int) {
        guard agentCount > 0 else { return }
        selectedIndex = (selectedIndex - 1 + agentCount) % agentCount
    }
}

struct HUDContentView: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var expansionState: HUDExpansionState
    @ObservedObject var ntfyScheduler: NtfyScheduler
    @ObservedObject var themeConfig: ThemeConfig
    @ObservedObject var tagStore: TagStore
    @Environment(\.notchInset) private var notchInset
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var isHoverExpanded = false
    @State private var isHovering = false
    @State private var knownAgentIds: Set<String> = []
    @State private var newAgentIds: Set<String> = []
    let onAgentClick: (Agent) -> Void

    private var isExpanded: Bool {
        isHoverExpanded || expansionState.isKeyboardExpanded
    }

    private var resolvedChildren: [String: [Agent]] {
        var result: [String: [Agent]] = [:]
        for (parentId, childIds) in store.childSessionIds {
            result[parentId] = childIds.compactMap { id in store.agents.first { $0.id == id } }
        }
        return result
    }



    var body: some View {
        VStack(spacing: 0) {
            content
                .environment(\.colorScheme, hudColorScheme)
                .padding(.top, notchInset)
                .onHover { hovering in
                    if themeConfig.hoverToExpandDisabled { return }
                    isHovering = hovering
                    if hovering {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            if !isHovering { return }
                            withAnimation(.spring(duration: 0.35, bounce: 0.1)) {
                                isHoverExpanded = true
                            }
                        }
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            if isHovering
                                || expansionState.isRenaming
                                || expansionState.isShowingPermission
                                || expansionState.isShowingStatusOverride
                                || expansionState.isShowingTagFilter { return }
                            withAnimation(.spring(duration: 0.35, bounce: 0.1)) {
                                isHoverExpanded = false
                            }
                        }
                    }
                }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: store.agents.map(\.id)) { ids in
            let currentIds = Set(ids)
            newAgentIds = currentIds.subtracting(knownAgentIds)
            knownAgentIds = currentIds
        }
        .onChange(of: isExpanded) { expanded in
            if !expanded {
                newAgentIds = []
                // Collapsing always returns to a single row next time it opens.
                expansionState.expandedRowCount = 1
            }
        }
    }

    /// The HUD hangs from the notch on a solid black panel by default, so its
    /// text has to contrast with that panel, not with the system appearance.
    /// A custom solid color picks light or dark by its luminance; materials
    /// and glass are drawn by the system and follow its appearance.
    private var hudColorScheme: ColorScheme {
        guard themeConfig.backgroundEnabled else { return .dark }
        switch resolvedBackgroundStyle {
        case .color(let color):
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
            let luminance = 0.299 * ns.redComponent + 0.587 * ns.greenComponent + 0.114 * ns.blueComponent
            return luminance < 0.5 ? .dark : .light
        case .material, .glass, .glassClear:
            return systemColorScheme
        }
    }

    private var resolvedBackgroundStyle: BackgroundStyle {
        switch themeConfig.backgroundKind {
        case .color: return .color(themeConfig.backgroundColor)
        case .material: return .material
        case .glass: return .glass
        case .glassClear: return .glassClear
        }
    }

    @ViewBuilder
    private var content: some View {
        if isExpanded {
            ExpandedView(
                agents: store.sortedTopLevelAgents,
                snoozedIds: store.snoozedSessionIds,
                inFlightIds: store.conductorDemotedIds,
                orchestratedIds: Set(store.agents.filter { store.isOrchestrated($0) }.map(\.id)),
                orchestrateLinkedIds: Set(store.agents.filter { store.isOrchestrateLinked($0) }.map(\.id)),
                snoozeUntil: store.snoozeUntil,
                indefiniteSnoozeIds: store.indefiniteSnoozeIds,
                notifiedIds: ntfyScheduler.notifiedSessionIds,
                childAgents: resolvedChildren,
                selectedIndex: expansionState.isKeyboardExpanded ? expansionState.selectedIndex : nil,
                theme: themeConfig.selectedTheme,
                prominentStateChangesEnabled: !themeConfig.prominentStateChangesDisabled,
                showAppIcons: store.appIconVisibility != .never,
                hostAppIcons: store.hostAppIcons,
                backgroundStyle: themeConfig.backgroundEnabled ? resolvedBackgroundStyle : .color(.black),
                cronSessionIds: store.cronSessionIds,
                dismissedClockIds: store.dismissedClockIds,
                customNames: store.customNames,
                supersetWorkspaceNames: store.supersetWorkspaceNames,
                onAgentClick: { agent in
                    onAgentClick(agent)
                    expansionState.collapse()
                },
                onRequestSnooze: { agent in expansionState.showSnooze(for: agent) },
                onSnooze: { agent, duration in
                    store.snooze(agent, for: duration)
                    expansionState.clearSnooze()
                },
                onRequestUnlink: { agent in expansionState.showUnlink(for: agent) },
                onUnlink: { agent, duration in
                    store.stopOrchestrating(agent, for: duration)
                    expansionState.clearSnooze()
                },
                snoozePickerIsUnlink: expansionState.snoozeIsUnlink,
                snoozePickerAgent: expansionState.snoozeAgent,
                snoozePickerIndex: expansionState.snoozeIndex,
                onSnoozePickerCancel: { expansionState.clearSnooze() },
                onDismiss: { store.dismiss($0) },
                onDismissChild: { store.dismiss($0) },
                onDismissClock: { store.dismissClock(for: $0) },
                onRename: { agent, name in store.setCustomName(name, for: agent) },
                onClearName: { store.clearCustomName(for: $0) },
                onRenameStateChanged: { expansionState.isRenaming = $0 },
                onStatusOverride: { agent, status in
                    store.setStatusOverride(status, for: agent)
                    expansionState.clearStatusOverride()
                },
                onUnsnooze: { agent in
                    store.unsnooze(agent)
                    expansionState.clearStatusOverride()
                },
                statusOverrideAgent: expansionState.statusOverrideAgent,
                onStatusOverrideCancel: { expansionState.clearStatusOverride() },
                permissionAgent: expansionState.permissionAgent,
                permissionOptions: expansionState.permissionOptions,
                isLoadingPermission: expansionState.isLoadingPermission,
                onPermissionSelect: { agent, index in
                    expansionState.clearPermission()
                    Task.detached {
                        let result = try await CommandExecutor.execute(
                            command: .selectOption, agent: agent, text: nil, optionIndex: index
                        )
                        if !result.success {
                            DebugLog.shared.log("Permission option select failed: \(result.error ?? "")")
                        }
                    }
                },
                onPermissionGoToAgent: { agent in
                    expansionState.clearPermission()
                    expansionState.collapse()
                    onAgentClick(agent)
                },
                onPermissionCancel: {
                    expansionState.clearPermission()
                },
                onRowCountChange: { rows in
                    expansionState.expandedRowCount = rows
                },
                tags: tagStore.tags,
                tagFilter: tagStore.hudFilter,
                isShowingTagFilter: expansionState.isShowingTagFilter,
                tagFilterIndex: expansionState.tagFilterIndex,
                onRequestTagFilter: { expansionState.showTagFilter() },
                onToggleTagFilter: { tagStore.toggleHUDFilter(tagId: $0) },
                onToggleUntaggedFilter: { tagStore.toggleHUDUntaggedFilter() },
                onClearTagFilter: { tagStore.clearHUDFilter() },
                onTagFilterCancel: { expansionState.clearTagFilter() }
            )
            .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
        } else {
            CollapsedView(
                agents: store.collapsedAgents,
                newAgentIds: newAgentIds,
                notifiedIds: ntfyScheduler.notifiedSessionIds,
                childAgents: resolvedChildren,
                hideWhileCollapsed: store.hideWhileCollapsed,
                peekingIds: store.peekingIds,
                theme: themeConfig.selectedTheme,
                prominentStateChangesEnabled: !themeConfig.prominentStateChangesDisabled,
                showAppIcons: store.appIconVisibility == .always,
                hostAppIcons: store.hostAppIcons,
                cronSessionIds: store.cronSessionIds,
                backgroundStyle: (themeConfig.backgroundEnabled && themeConfig.backgroundShownWhenCollapsed) ? resolvedBackgroundStyle : nil
            )
            .transition(.opacity.combined(with: .scale(scale: 1.05, anchor: .top)))
        }
    }
}
