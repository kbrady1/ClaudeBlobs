import SwiftUI
import AppKit

struct ExpandedView: View {
    let agents: [Agent]
    let snoozedIds: Set<String>
    /// Sessions the Conductor says are still running work. Dimmed like a
    /// snoozed blob, but they keep their real status colour.
    var inFlightIds: Set<String> = []
    /// Sessions an /orchestrate run is driving. Dimmed like a snoozed blob and
    /// badged with the orchestrated accent icon.
    var orchestratedIds: Set<String> = []
    /// Sessions in a live `/orchestrate` run, driven or handed back. They show
    /// the link badge; only `orchestratedIds` can be unlinked.
    var orchestrateLinkedIds: Set<String> = []
    var snoozeUntil: [String: Date] = [:]
    var indefiniteSnoozeIds: Set<String> = []
    var notifiedIds: Set<String> = []
    var childAgents: [String: [Agent]] = [:]
    let selectedIndex: Int?
    var theme: ColorTheme = .trafficLight
    var prominentStateChangesEnabled: Bool = true
    var showAppIcons: Bool = true
    var hostAppIcons: [Int: NSImage] = [:]
    var backgroundStyle: BackgroundStyle = .color(.black)
    var cronSessionIds: Set<String> = []
    var dismissedClockIds: Set<String> = []
    var customNames: [String: String] = [:]
    var supersetWorkspaceNames: [String: String] = [:]
    let onAgentClick: (Agent) -> Void
    var onRequestSnooze: ((Agent) -> Void)?
    let onSnooze: (Agent, SnoozeDuration) -> Void
    /// Hover-X on the orchestrated chain badge asks for an unlink duration.
    var onRequestUnlink: ((Agent) -> Void)?
    var onUnlink: ((Agent, SnoozeDuration) -> Void)?
    /// True when the open duration picker unlinks instead of snoozing.
    var snoozePickerIsUnlink: Bool = false
    var snoozePickerAgent: Agent?
    var snoozePickerIndex: Int = 0
    var onSnoozePickerCancel: (() -> Void)?
    let onDismiss: (Agent) -> Void
    var onDismissChild: ((Agent) -> Void)?
    var onDismissClock: ((Agent) -> Void)?
    var onRename: ((Agent, String) -> Void)?
    var onClearName: ((Agent) -> Void)?
    var onRenameStateChanged: ((Bool) -> Void)?
    var onStatusOverride: ((Agent, AgentStatus) -> Void)?
    var onUnsnooze: ((Agent) -> Void)?
    var statusOverrideAgent: Agent?
    var onStatusOverrideCancel: (() -> Void)?
    var permissionAgent: Agent?
    var permissionOptions: [String] = []
    var isLoadingPermission: Bool = false
    var onPermissionSelect: ((Agent, Int) -> Void)?
    var onPermissionGoToAgent: ((Agent) -> Void)?
    var onPermissionCancel: (() -> Void)?
    /// Reports how many card rows are currently shown so the host panel can
    /// resize. Called on appear and whenever the overflow rows expand.
    var onRowCountChange: ((Int) -> Void)?
    /// HUD tag filter. The filter button shows while the filter is active or
    /// the filter popover is open.
    var tags: [AgentTag] = []
    var tagFilter = TagFilter()
    var isShowingTagFilter: Bool = false
    var tagFilterIndex: Int = 0
    var onRequestTagFilter: (() -> Void)?
    var onToggleTagFilter: ((String) -> Void)?
    var onToggleUntaggedFilter: (() -> Void)?
    var onClearTagFilter: (() -> Void)?
    var onTagFilterCancel: (() -> Void)?
    @Environment(\.notchInset) private var notchInset
    @State private var renamingAgent: Agent?
    @State private var renameText: String = ""
    /// Frozen snapshot of agents while rename popover is open, preventing reorder from killing the popover.
    @State private var frozenAgents: [Agent]?
    @State private var showPermissionHint = false
    @State private var permissionHintTimer: Timer?
    /// When true, overflow agents wrap onto additional rows instead of collapsing
    /// into a "+n" indicator. Reset whenever the expanded view is recreated
    /// (i.e. it returns to a single row each time the HUD re-expands).
    @State private var showAllRows = false

    /// Max cards on a single row before the "+n" overflow indicator appears.
    private static let cardsPerRow = 9

    private var displayAgents: [Agent] {
        frozenAgents ?? agents
    }

    /// Agents grouped into rows of `cardsPerRow`, paired with each agent's
    /// global index so selection highlighting stays correct across rows.
    private var agentRows: [[(index: Int, agent: Agent)]] {
        let indexed = Array(displayAgents.enumerated()).map { (index: $0.offset, agent: $0.element) }
        return stride(from: 0, to: indexed.count, by: Self.cardsPerRow).map {
            Array(indexed[$0..<min($0 + Self.cardsPerRow, indexed.count)])
        }
    }

    /// How many card rows are currently rendered: a single row when collapsed,
    /// otherwise one row per `cardsPerRow` agents.
    private var visibleRowCount: Int {
        showAllRows ? max(1, agentRows.count) : 1
    }

    private func displayName(for agent: Agent) -> String {
        agent.displayLabel(customName: customNames[agent.sessionId], workspaceNames: supersetWorkspaceNames)
    }

    private func beginRename(_ agent: Agent) {
        frozenAgents = agents
        renameText = displayName(for: agent)
        renamingAgent = agent
        onRenameStateChanged?(true)
    }

    private func endRename() {
        renamingAgent = nil
        frozenAgents = nil
        onRenameStateChanged?(false)
    }

    private func commitRename() {
        guard let agent = renamingAgent else { return }
        let trimmed = renameText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == agent.directoryLabel {
            onClearName?(agent)
        } else {
            onRename?(agent, trimmed)
        }
        endRename()
    }

    /// True when the single row shows the "+n" overflow button. The tag filter
    /// button then sits under it in the same column.
    private var showsOverflowButton: Bool {
        !showAllRows && displayAgents.count > Self.cardsPerRow
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            cardRows
            if !showsOverflowButton {
                tagFilterButton
            }
        }
        .onAppear {
            showPermissionHintIfNeeded()
            onRowCountChange?(visibleRowCount)
        }
        .onChange(of: showAllRows) { _ in onRowCountChange?(visibleRowCount) }
        .onChange(of: agentRows.count) { _ in onRowCountChange?(visibleRowCount) }
        .onChange(of: selectedIndex) { _ in showPermissionHintIfNeeded() }
        .onChange(of: agents.map(\.status)) { _ in
            // Auto-dismiss permission popover if agent leaves permission state
            if let agent = permissionAgent,
               agents.first(where: { $0.id == agent.id })?.status != .permission {
                onPermissionCancel?()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .renameSelectedAgent)) { notification in
            guard let sessionId = notification.object as? String,
                  let agent = agents.first(where: { $0.sessionId == sessionId }) else { return }
            beginRename(agent)
        }
        .padding(12)
        .background(
            Group {
                ZStack {
                    let shape = UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 20,
                        bottomTrailingRadius: 20,
                        topTrailingRadius: 0
                    )
                    switch backgroundStyle {
                    case .color(let color):
                        shape.fill(color)
                    case .material:
                        shape.fill(.ultraThinMaterial)
                    case .glass:
                        if #available(macOS 26.0, *) {
                            shape
                                .fill(.clear)
                                .glassEffect(.regular, in: shape)
                        } else {
                            shape.fill(.ultraThinMaterial)
                        }
                    case .glassClear:
                        if #available(macOS 26.0, *) {
                            shape
                                .fill(.clear)
                                .glassEffect(.clear, in: shape)
                        } else {
                            shape.fill(.ultraThinMaterial)
                        }
                    }
                    if !backgroundStyle.isGlass {
                        BorderShape()
                            .stroke(borderColor, lineWidth: 1)
                    }
                }
            }
            // Push background up under the notch/screen edge. For glass, add an extra
            // few pixels so glassEffect's intrinsic top border is clipped off-screen.
            .padding(.top, -(notchInset + (backgroundStyle.isGlass ? 4 : 0)))
        )
    }

    /// Card rows: a single row with a "+n" overflow button, or every row.
    private var cardRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            if displayAgents.isEmpty && tagFilter.isActive {
                Text("No sessions match the tag filter")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(height: 44)
            } else if showAllRows {
                ForEach(Array(agentRows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(row, id: \.agent.id) { entry in
                            cardButton(entry.agent, index: entry.index)
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(displayAgents.prefix(Self.cardsPerRow).enumerated()), id: \.element.id) { index, agent in
                        cardButton(agent, index: index)
                    }
                    if showsOverflowButton {
                        // "+n" at the top, tag filter at the bottom of the row.
                        VStack(spacing: 4) {
                            Button {
                                withAnimation(.spring(duration: 0.35, bounce: 0.1)) {
                                    showAllRows = true
                                }
                            } label: {
                                Text("+\(displayAgents.count - Self.cardsPerRow)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.secondary)
                                    .frame(width: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Show all sessions")
                            Spacer(minLength: 0)
                            tagFilterButton
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                // Lets the trailing column stretch to the height of the cards.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Filter icon with the active tag colours. Anchors the tag filter popover.
    private var tagFilterButton: some View {
        Button { onRequestTagFilter?() } label: {
            VStack(spacing: 4) {
                Image(systemName: tagFilter.isActive
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 14))
                    .foregroundColor(tagFilter.isActive ? .primary : .secondary.opacity(0.7))
                HStack(spacing: 2) {
                    ForEach(tags.filter { tagFilter.tagIds.contains($0.id) }) { tag in
                        Circle().fill(tag.color).frame(width: 5, height: 5)
                    }
                    if tagFilter.untagged {
                        Circle().fill(Color(white: 0.6)).frame(width: 5, height: 5)
                    }
                }
            }
            .frame(minWidth: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tagFilterHelpText)
        .popover(isPresented: Binding(
            get: { isShowingTagFilter },
            set: { if !$0 { onTagFilterCancel?() } }
        )) {
            TagFilterPopover(
                tags: tags,
                filter: tagFilter,
                highlightedIndex: tagFilterIndex,
                onToggleTag: { onToggleTagFilter?($0) },
                onToggleUntagged: { onToggleUntaggedFilter?() },
                onClear: { onClearTagFilter?() }
            )
        }
    }

    private var tagFilterHelpText: String {
        var names = tags.filter { tagFilter.tagIds.contains($0.id) }.map(\.name)
        if tagFilter.untagged { names.append("Untagged") }
        return names.isEmpty ? "Tag filter (T)" : "Showing \(names.joined(separator: ", ")) (T)"
    }

    /// A single tappable agent card with its rename / permission / status-override popovers.
    /// `index` is the agent's global position, used for selection highlighting.
    @ViewBuilder
    private func cardButton(_ agent: Agent, index: Int) -> some View {
        Button { onAgentClick(agent) } label: {
            agentCard(agent, isSelected: selectedIndex == index)
        }
        .buttonStyle(.plain)
        .help(inFlightIds.contains(agent.id) ? "Still running work — nothing to do here yet" : "")
        .opacity(snoozedIds.contains(agent.id) || inFlightIds.contains(agent.id) || orchestratedIds.contains(agent.id) ? 0.45 : (cronSessionIds.contains(agent.id) || agent.isMonitorActive || agent.isScheduledWakeup) && agent.isDone && agent.toolFailure == nil ? 0.45 : agent.status == .working ? 0.7 : 1.0)
        .contextMenu {
            Button("Rename\u{2026}") { beginRename(agent) }
            if customNames[agent.sessionId] != nil {
                Button("Clear Name") { onClearName?(agent) }
            }
        }
        .popover(isPresented: Binding(
            get: { renamingAgent?.id == agent.id },
            set: { if !$0 { endRename() } }
        )) {
            RenamePopover(
                text: $renameText,
                hasCustomName: customNames[agent.sessionId] != nil,
                onCommit: commitRename,
                onClear: {
                    onClearName?(agent)
                    endRename()
                }
            )
        }
        .popover(isPresented: Binding(
            get: { permissionAgent?.id == agent.id },
            set: { if !$0 { onPermissionCancel?() } }
        )) {
            PermissionOptionsPopover(
                agent: agent,
                options: permissionOptions,
                isLoading: isLoadingPermission,
                onSelect: { idx in onPermissionSelect?(agent, idx) },
                onGoToAgent: { onPermissionGoToAgent?(agent) },
                onCancel: { onPermissionCancel?() }
            )
        }
        .popover(isPresented: Binding(
            get: { statusOverrideAgent?.id == agent.id },
            set: { if !$0 { onStatusOverrideCancel?() } }
        )) {
            StatusOverridePopover(
                isSnoozed: snoozedIds.contains(agent.id),
                theme: theme,
                onSelect: { status in onStatusOverride?(agent, status) },
                onWake: { onUnsnooze?(agent) }
            )
        }
    }

    private var borderColor: Color {
        switch backgroundStyle {
        case .color(let color):
            return ExpandedView.shadedBorderColor(from: color)
        case .material, .glass, .glassClear:
            return Color.primary.opacity(0.15)
        }
    }

    private static func shadedBorderColor(from color: Color) -> Color {
        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.black
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        nsColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        // For very dark backgrounds, lighten more so the border is still visible.
        // For lighter backgrounds, shade slightly darker.
        let delta: CGFloat
        let direction: CGFloat
        if luminance < 0.15 {
            delta = 0.18
            direction = 1
        } else if luminance < 0.5 {
            delta = 0.12
            direction = 1
        } else {
            delta = 0.12
            direction = -1
        }
        let nr = max(0, min(1, r + delta * direction))
        let ng = max(0, min(1, g + delta * direction))
        let nb = max(0, min(1, b + delta * direction))
        return Color(red: nr, green: ng, blue: nb)
    }

    private func showPermissionHintIfNeeded() {
        permissionHintTimer?.invalidate()
        guard let index = selectedIndex,
              index < displayAgents.count else {
            showPermissionHint = false
            return
        }
        let agent = displayAgents[index]
        if agent.status == .permission && agent.isCmuxSession {
            showPermissionHint = true
            permissionHintTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.25)) {
                        showPermissionHint = false
                    }
                }
            }
        } else {
            showPermissionHint = false
        }
    }

    private func snoozeHelpText(for agent: Agent) -> String {
        if indefiniteSnoozeIds.contains(agent.id) { return "Snoozed indefinitely" }
        guard let wakeDate = snoozeUntil[agent.id] else { return "Snoozed until the next message" }
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "Snoozed until \(formatter.string(from: wakeDate))"
    }

    private func effectiveStatus(_ agent: Agent) -> AgentStatus {
        Agent.effectiveStatus(of: agent, children: childAgents[agent.id] ?? [])
    }

    private func mostUrgentChild(_ agent: Agent) -> Agent? {
        Agent.mostUrgentChild(of: agent, children: childAgents[agent.id] ?? [])
    }

    /// Whether any visible agent has child sub-agents (used for uniform card height).
    private var anyAgentHasChildren: Bool {
        let visible = showAllRows ? displayAgents : Array(displayAgents.prefix(Self.cardsPerRow))
        return visible.contains { agent in
            let kids = childAgents[agent.id] ?? []
            let isDelegating = effectiveStatus(agent) == .delegating
            return isDelegating ? !kids.isEmpty : kids.count > 1
        }
    }

    private func agentCard(_ agent: Agent, isSelected: Bool = false) -> some View {
        let kids = childAgents[agent.id] ?? []
        let resolved = effectiveStatus(agent)
        let urgent = mostUrgentChild(agent)
        return VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 0) {
                    AgentSpriteView(
                        status: resolved,
                        size: 40,
                        isSnoozed: snoozedIds.contains(agent.id),
                        theme: theme,
                        prominentStateChangesEnabled: prominentStateChangesEnabled,
                        isCoding: agent.isCoding,
                        isSearching: agent.isSearching,
                        isExploring: agent.isExploring,
                        isMcpTool: agent.isMcpTool,
                        isTesting: agent.isTesting,
                        isDone: agent.isDone,
                        hasNotified: notifiedIds.contains(agent.id),
                        staleness: agent.staleness,
                        isPlanApproval: resolved == agent.status ? agent.isPlanApproval : (urgent?.isPlanApproval ?? false),
                        isAskingQuestion: resolved == agent.status ? agent.isAskingQuestion : (urgent?.isAskingQuestion ?? false),
                        isBashPermission: resolved == agent.status ? agent.isBashPermission : (urgent?.isBashPermission ?? false),
                        isFilePermission: resolved == agent.status ? agent.isFilePermission : (urgent?.isFilePermission ?? false),
                        isWebPermission: resolved == agent.status ? agent.isWebPermission : (urgent?.isWebPermission ?? false),
                        isMcpPermission: resolved == agent.status ? agent.isMcpPermission : (urgent?.isMcpPermission ?? false),
                        isGithubPermission: resolved == agent.status ? agent.isGithubPermission : (urgent?.isGithubPermission ?? false),
                        isGithubTool: agent.isGithubTool,
                        isCronSession: cronSessionIds.contains(agent.id),
                        isScheduledWakeup: agent.isScheduledWakeup,
                        isMonitorActive: agent.isMonitorActive,
                        isOrchestrated: orchestrateLinkedIds.contains(agent.id),
                        isTaskJustCompleted: agent.isTaskJustCompleted,
                        isInterrupted: agent.isInterrupted,
                        isToolFailure: agent.isToolFailure,
                        isAPIError: agent.isAPIError,
                        appIcon: showAppIcons ? hostAppIcons[agent.pid] : nil,
                        appIconShowsBorder: true,
                        useGlassBlob: true,
                        onClockDismiss: onDismissClock.map { dismiss in { dismiss(agent) } },
                        clockDismissed: dismissedClockIds.contains(agent.id),
                        onOrchestrateUnlink: orchestratedIds.contains(agent.id)
                            ? onRequestUnlink.map { request in { request(agent) } } : nil
                    )
                    .frame(width: 48, height: 44)
                    .popover(isPresented: Binding(
                        get: { snoozePickerIsUnlink && snoozePickerAgent?.id == agent.id },
                        set: { if !$0 { onSnoozePickerCancel?() } }
                    )) {
                        SnoozeDurationPopover(title: "Unlink for\u{2026}", highlightedIndex: snoozePickerIndex) { duration in
                            onUnlink?(agent, duration)
                        }
                    }

                    // Uniform spacer for child blobs area; overlay actual blobs with offset
                    if anyAgentHasChildren {
                        Spacer()
                            .overlay {
                                if (resolved == .delegating ? !kids.isEmpty : kids.count > 1) {
                                    HStack(spacing: 2) {
                                        ForEach(kids.prefix(3)) { child in
                                            MiniAgentBlob(
                                                status: child.status,
                                                staleness: child.staleness,
                                                theme: theme,
                                                onDismiss: onDismissChild.map { dismiss in { dismiss(child) } }
                                            )
                                        }
                                        if kids.count > 3 {
                                            Text("+\(kids.count - 3)")
                                                .font(.system(size: 6, weight: .medium))
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .offset(y: -5)
                                }
                            }
                            .frame(height: 8)
                    }
                }

                if !snoozedIds.contains(agent.id) {
                    Button {
                        onRequestSnooze?(agent)
                    } label: {
                        Image(systemName: "moon.fill")
                            .font(.system(size: 8))
                            .foregroundColor(.secondary)
                            .padding(3)
                            .background(
                                Circle()
                                    .strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1)
                                    .background(Circle().fill(.ultraThinMaterial))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Snooze\u{2026}")
                    .popover(isPresented: Binding(
                        get: { !snoozePickerIsUnlink && snoozePickerAgent?.id == agent.id },
                        set: { if !$0 { onSnoozePickerCancel?() } }
                    )) {
                        SnoozeDurationPopover(highlightedIndex: snoozePickerIndex) { duration in
                            onSnooze(agent, duration)
                        }
                    }
                } else {
                    Button {
                        onDismiss(agent)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundColor(.secondary)
                            .padding(3)
                            .background(
                                Circle()
                                    .strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1)
                                    .background(Circle().fill(.ultraThinMaterial))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(snoozeHelpText(for: agent))
                }
            }

            Text(displayName(for: agent))
                .font(.system(size: 9))
                .foregroundColor(customNames[agent.sessionId] != nil ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 80)

            ScrollingSpeechBubble(text: agent.speechBubbleText)
                .opacity(showPermissionHint && isSelected && agent.status == .permission && agent.isCmuxSession ? 0 : 1)
                .overlay {
                    if showPermissionHint && isSelected && agent.status == .permission && agent.isCmuxSession {
                        Text("⇧↵ to respond")
                            .font(.system(size: 8, weight: .medium))
                            .foregroundColor(.orange)
                            .transition(.opacity)
                    }
                }
        }
        .frame(width: 80)
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(isSelected ? 0.6 : 0), lineWidth: 1.5)
        )
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }
}

extension Notification.Name {
    static let renameSelectedAgent = Notification.Name("renameSelectedAgent")
}

/// Border that draws only on the left, right, and bottom edges (no top border).
private struct BorderShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 20
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
        path.addArc(
            center: CGPoint(x: rect.minX + radius, y: rect.maxY - radius),
            radius: radius,
            startAngle: .degrees(180),
            endAngle: .degrees(90),
            clockwise: true
        )
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.maxY))
        path.addArc(
            center: CGPoint(x: rect.maxX - radius, y: rect.maxY - radius),
            radius: radius,
            startAngle: .degrees(90),
            endAngle: .degrees(0),
            clockwise: true
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

/// Popover for overriding a blob's apparent status.
private struct StatusOverridePopover: View {
    var isSnoozed: Bool
    var theme: ColorTheme
    var onSelect: (AgentStatus) -> Void
    var onWake: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Override status")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            HStack(spacing: 6) {
                statusButton(.waiting, label: "Waiting", key: "1")
                statusButton(.starting, label: "Starting", key: "2")
                statusButton(.working, label: "Working", key: "3")
                if isSnoozed {
                    Button(action: onWake) {
                        HStack(spacing: 4) {
                            Image(systemName: "sun.max.fill")
                            Text("Wake")
                            Text("4").font(.system(size: 9)).foregroundColor(.secondary)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.gray.opacity(0.25))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
    }

    private func statusButton(_ status: AgentStatus, label: String, key: String) -> some View {
        Button(action: { onSelect(status) }) {
            HStack(spacing: 6) {
                Circle()
                    .fill(status.color(for: theme))
                    .frame(width: 10, height: 10)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                Text(key)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.gray.opacity(0.18))
            )
        }
        .buttonStyle(.plain)
    }
}

/// Popover for renaming a blob.
private struct RenamePopover: View {
    @Binding var text: String
    var hasCustomName: Bool
    var onCommit: () -> Void
    var onClear: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .onSubmit { onCommit() }
            HStack(spacing: 8) {
                if hasCustomName {
                    Button("Clear") { onClear() }
                }
                Spacer()
                Button("Rename") { onCommit() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }
}

/// A tiny 14px blob representing a sub-agent, showing status color and simple face.
/// When `onDismiss` is non-nil, hovering reveals an X overlay; clicking invokes the callback.
private struct MiniAgentBlob: View {
    let status: AgentStatus
    var staleness: AgentStaleness = .active
    var theme: ColorTheme = .trafficLight
    var onDismiss: (() -> Void)?

    @State private var isHovered: Bool = false

    var body: some View {
        let blob = ZStack {
            RoundedRectangle(cornerRadius: 3)
                .fill(status.color(for: theme))
                .frame(width: 14, height: 14)
            // Minimal face: two dots for eyes
            if staleness == .stale || staleness == .hung {
                // X eyes
                Path { path in
                    path.move(to: CGPoint(x: 3, y: 3))
                    path.addLine(to: CGPoint(x: 6, y: 6))
                    path.move(to: CGPoint(x: 6, y: 3))
                    path.addLine(to: CGPoint(x: 3, y: 6))
                    path.move(to: CGPoint(x: 8, y: 3))
                    path.addLine(to: CGPoint(x: 11, y: 6))
                    path.move(to: CGPoint(x: 11, y: 3))
                    path.addLine(to: CGPoint(x: 8, y: 6))
                }
                .stroke(.black, lineWidth: 1)
            } else {
                Circle().fill(.black).frame(width: 3, height: 3).offset(x: -2, y: -1)
                Circle().fill(.black).frame(width: 3, height: 3).offset(x: 2, y: -1)
            }

            if isHovered && onDismiss != nil {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 14, height: 14)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundColor(.white)
            }
        }
        .saturation(staleness == .hung ? 0 : 1)

        if let onDismiss {
            Button(action: onDismiss) { blob }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .help("Remove sub-agent status")
        } else {
            blob
        }
    }
}
