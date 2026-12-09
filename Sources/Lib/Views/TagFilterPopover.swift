import SwiftUI

/// Multi-select popover for the HUD tag filter. Rows are the tags (keys 1–9),
/// then "Untagged" (key N), then "Show all" (key 0). Choosing a row toggles
/// the row and keeps the popover open.
struct TagFilterPopover: View {
    let tags: [AgentTag]
    let filter: TagFilter
    var highlightedIndex: Int = 0
    var onToggleTag: (String) -> Void
    var onToggleUntagged: () -> Void
    var onClear: () -> Void

    /// Row count: every tag, plus "Untagged", plus "Show all".
    static func rowCount(tagCount: Int) -> Int { tagCount + 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Show tags\u{2026}")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(tags.enumerated()), id: \.element.id) { index, tag in
                    row(
                        index: index,
                        title: tag.name,
                        color: tag.color,
                        shortcut: index < 9 ? "\(index + 1)" : nil,
                        isOn: filter.tagIds.contains(tag.id)
                    ) { onToggleTag(tag.id) }
                }
                row(
                    index: tags.count,
                    title: "Untagged",
                    color: Color(white: 0.6),
                    shortcut: "N",
                    isOn: filter.untagged,
                    action: onToggleUntagged
                )
                Divider().padding(.vertical, 2)
                row(
                    index: tags.count + 1,
                    title: "Show all",
                    color: nil,
                    shortcut: "0",
                    isOn: !filter.isActive,
                    action: onClear
                )
            }
            Text("Esc or T to close")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
        }
        .frame(width: 180)
        .padding(12)
    }

    private func row(
        index: Int,
        title: String,
        color: Color?,
        shortcut: String?,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 11))
                    .foregroundColor(isOn ? .accentColor : .secondary)
                if let color {
                    Circle().fill(color).frame(width: 8, height: 8)
                }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(highlightedIndex == index ? Color.primary.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
