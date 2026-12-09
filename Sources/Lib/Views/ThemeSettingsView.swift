import SwiftUI

struct ThemeSettingsView: View {
    @ObservedObject var config: ThemeConfig

    private var availableBackgroundKinds: [BackgroundKind] {
        if #available(macOS 26.0, *) {
            return BackgroundKind.allCases
        } else {
            return BackgroundKind.allCases.filter { $0 != .glass && $0 != .glassClear }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Appearance")
            Picker("", selection: $config.appearanceMode) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.bottom, 4)

            Divider().padding(.vertical, 8)

            sectionTitle("Theme")
            ForEach(AppTheme.allCases, id: \.self) { theme in
                themeRow(theme)
                if theme != AppTheme.allCases.last {
                    Divider().padding(.leading, 40)
                }
            }

            Divider().padding(.vertical, 8)

            sectionTitle("Blob colors")
            HStack {
                Picker("", selection: $config.blobColorOverride) {
                    Text("Match theme").tag(ColorTheme?.none)
                    Divider()
                    ForEach(ColorTheme.standalone, id: \.self) { blob in
                        Text(blob.displayName).tag(ColorTheme?.some(blob))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
                Spacer()
                statusDots(config.selectedTheme, size: 12)
            }
            .padding(.horizontal, 12)

            Divider().padding(.vertical, 8)

            Toggle(isOn: $config.backgroundEnabled) {
                Text("Background")
            }
            .padding(.horizontal, 12)

            if config.backgroundEnabled {
                HStack {
                    Text("Style")
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: $config.backgroundKind) {
                        ForEach(availableBackgroundKinds, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)

                if config.backgroundKind == .color {
                    HStack {
                        Text("Color")
                            .foregroundColor(.secondary)
                        ColorPicker("", selection: $config.backgroundColor, supportsOpacity: false)
                            .labelsHidden()
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                }

                Toggle(isOn: $config.backgroundShownWhenCollapsed) {
                    Text("Show when collapsed")
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 380)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(.secondary)
            .tracking(0.5)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
    }

    private func themeRow(_ theme: AppTheme) -> some View {
        let isSelected = config.appTheme == theme
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                config.appTheme = theme
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? .accentColor : .secondary)
                    .frame(width: 20)
                Text(theme.displayName)
                    .frame(maxWidth: .infinity, alignment: .leading)
                swatch(theme.light)
                swatch(theme.dark)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A miniature of one variant: its background, a card, and its accents.
    private func swatch(_ palette: Palette) -> some View {
        let accents = [palette.green, palette.blue, palette.orange, palette.red, palette.purple]
        return HStack(spacing: 3) {
            ForEach(accents.indices, id: \.self) { i in
                Circle().fill(accents[i]).frame(width: 7, height: 7)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(palette.surface))
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 7).fill(palette.bgBottom))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.12)))
        .help(palette.isDark ? "Dark variant" : "Light variant")
    }

    private func statusDots(_ blob: ColorTheme, size: CGFloat) -> some View {
        HStack(spacing: 4) {
            ForEach(AgentStatus.allCases, id: \.self) { status in
                Circle()
                    .fill(status.color(for: blob))
                    .frame(width: size, height: size)
            }
        }
    }
}
