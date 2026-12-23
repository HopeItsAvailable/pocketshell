import SwiftUI

/// Compact Termius-style top multi-session tab strip.
/// Automatically hides when only one (or zero) session tabs are open.
public struct SessionTabStripView: View {
    public let tabs: [SessionTabModel]
    public let activeTabID: UUID?
    public let onSelectTab: (UUID) -> Void
    public let onCloseTab: (UUID) -> Void
    public let onAddTab: () -> Void

    public init(
        tabs: [SessionTabModel],
        activeTabID: UUID?,
        onSelectTab: @escaping (UUID) -> Void,
        onCloseTab: @escaping (UUID) -> Void,
        onAddTab: @escaping () -> Void
    ) {
        self.tabs = tabs
        self.activeTabID = activeTabID
        self.onSelectTab = onSelectTab
        self.onCloseTab = onCloseTab
        self.onAddTab = onAddTab
    }

    public var body: some View {
        if tabs.count > 1 {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tabs) { tab in
                            tabPill(for: tab, isActive: tab.id == activeTabID)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Button(action: onAddTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ObsidianTheme.mintAccent)
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(ObsidianTheme.elevatedSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(ObsidianTheme.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New terminal session")
            }
            .padding(.horizontal, 12)
            .background(ObsidianTheme.surface)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(ObsidianTheme.border)
                    .frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private func tabPill(for tab: SessionTabModel, isActive: Bool) -> some View {
        HStack(spacing: 7) {
            Button {
                onSelectTab(tab.id)
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(tab.status.indicatorColor)
                        .frame(width: 7, height: 7)

                    Text(tab.displayTitle)
                        .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? ObsidianTheme.textPrimary : ObsidianTheme.textSecondary)
                        .lineLimit(1)

                    if tab.hasUnreadOutput && !isActive {
                        Circle()
                            .fill(ObsidianTheme.mintAccent)
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.leading, 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.displayTitle)
            .accessibilityValue(tab.status.statusLabel)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityAction(named: "Close \(tab.displayTitle)") {
                onCloseTab(tab.id)
            }

            Button {
                onCloseTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isActive ? ObsidianTheme.textPrimary.opacity(0.8) : ObsidianTheme.textMuted)
                    .frame(width: 18, height: 18)
                    .background(
                        Circle()
                            .fill(ObsidianTheme.background.opacity(isActive ? 0.45 : 0.25))
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close \(tab.displayTitle)")
        }
        .padding(.trailing, 6)
        .frame(height: 32)
        .background(
            Capsule(style: .continuous)
                .fill(isActive ? ObsidianTheme.mintAccent.opacity(0.16) : ObsidianTheme.elevatedSurface)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    isActive ? ObsidianTheme.mintAccent.opacity(0.55) : ObsidianTheme.border,
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .contain)
    }
}
