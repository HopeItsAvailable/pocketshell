import SwiftUI

/// SSHHIP-inspired minimal Connections home screen.
///
/// Displays a top bar (`⚙` Settings, bold `Pocketshell` heading, mint `+` Add Host) and grouped
/// obsidian `CONNECTIONS` cards with terminal icon badge, `user@host:port`, subtitle, 5-dot theme
/// swatch preview, and chevron. Supports 1-tap connect plus swipe and context-menu edit/duplicate/delete.
public struct HostsListView: View {
    public let hosts: [HostCardModel]
    public let onConnect: (HostCardModel) -> Void
    public let onAddHost: () -> Void
    public let onEditHost: (HostCardModel) -> Void
    public let onDuplicateHost: (HostCardModel) -> Void
    public let onDeleteHost: (HostCardModel) -> Void
    public let onOpenSettings: () -> Void

    public init(
        hosts: [HostCardModel],
        onConnect: @escaping (HostCardModel) -> Void,
        onAddHost: @escaping () -> Void,
        onEditHost: @escaping (HostCardModel) -> Void,
        onDuplicateHost: @escaping (HostCardModel) -> Void,
        onDeleteHost: @escaping (HostCardModel) -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.hosts = hosts
        self.onConnect = onConnect
        self.onAddHost = onAddHost
        self.onEditHost = onEditHost
        self.onDuplicateHost = onDuplicateHost
        self.onDeleteHost = onDeleteHost
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar

            if hosts.isEmpty {
                emptyStateView
            } else {
                hostsList
            }
        }
        .background(ObsidianTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    // MARK: - Top Header Bar

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(ObsidianTheme.textSecondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")

                Spacer()

                Button(action: onAddHost) {
                    Image(systemName: "plus")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.mintAccent)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add Host")
            }

            Text("Pocketshell")
                .font(ObsidianTheme.screenTitleFont)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .tracking(-0.5)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    // MARK: - Grouped Connections List

    private var hostsList: some View {
        List {
            Section {
                ForEach(hosts) { host in
                    Button {
                        onConnect(host)
                    } label: {
                        HostCardRowView(host: host)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(ObsidianTheme.surface)
                    .listRowSeparatorTint(ObsidianTheme.border)
                    .listRowInsets(EdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 14))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            onDeleteHost(host)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .tint(ObsidianTheme.coralAccent)

                        Button {
                            onDuplicateHost(host)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        .tint(Color(hex: 0x475569))

                        Button {
                            onEditHost(host)
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(Color(hex: 0x2563EB))
                    }
                    .contextMenu {
                        Button {
                            onConnect(host)
                        } label: {
                            Label("Connect", systemImage: "terminal")
                        }

                        Button {
                            onEditHost(host)
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }

                        Button {
                            onDuplicateHost(host)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }

                        Divider()

                        Button(role: .destructive) {
                            onDeleteHost(host)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            } header: {
                Text("CONNECTIONS")
                    .font(ObsidianTheme.sectionHeaderFont)
                    .foregroundStyle(ObsidianTheme.textSecondary)
                    .tracking(0.8)
            } footer: {
                Text("Tap a host to connect. Swipe or long-press to edit, duplicate, or delete.")
                    .font(ObsidianTheme.captionFont)
                    .foregroundStyle(ObsidianTheme.textMuted)
                    .padding(.top, 6)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ObsidianTheme.background)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(ObsidianTheme.elevatedSurface)
                        .frame(width: 60, height: 60)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(ObsidianTheme.border, lineWidth: 1)
                        )

                    Image(systemName: "terminal")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.mintAccent)
                }

                VStack(spacing: 6) {
                    Text("No Connections Yet")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.textPrimary)

                    Text("Add your Tailscale WSL2, Windows OpenSSH, or macOS hosts for one-tap terminal access.")
                        .font(ObsidianTheme.bodyFont)
                        .foregroundStyle(ObsidianTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }

                Button(action: onAddHost) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                        Text("Add Host")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(ObsidianTheme.background)
                    .padding(.horizontal, 20)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(ObsidianTheme.mintAccent)
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(28)
            .frame(maxWidth: .infinity)
            .obsidianCard(cornerRadius: 18, fill: ObsidianTheme.surface)
            .padding(.horizontal, 20)
            .padding(.top, 24)

            Spacer()
        }
    }
}

/// Individual SSHHIP-styled host connection row with terminal badge, metadata, 5-dot swatch, and chevron.
public struct HostCardRowView: View {
    public let host: HostCardModel

    public init(host: HostCardModel) {
        self.host = host
    }

    public var body: some View {
        HStack(spacing: 14) {
            // Terminal icon badge
            ZStack {
                RoundedRectangle(cornerRadius: ObsidianTheme.badgeCornerRadius, style: .continuous)
                    .fill(ObsidianTheme.background)
                    .frame(width: 44, height: 44)
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.badgeCornerRadius, style: .continuous)
                            .strokeBorder(ObsidianTheme.border, lineWidth: 1)
                    )

                Image(systemName: "terminal")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.mintAccent)
            }

            // Host identity & metadata
            VStack(alignment: .leading, spacing: 3) {
                Text(host.name)
                    .font(ObsidianTheme.cardTitleFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)
                    .lineLimit(1)

                Text(host.addressDisplay)
                    .font(ObsidianTheme.monoAddressFont)
                    .foregroundStyle(ObsidianTheme.textSecondary)
                    .lineLimit(1)

                Text(host.subtitleDisplay)
                    .font(ObsidianTheme.captionFont)
                    .foregroundStyle(ObsidianTheme.textMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // 5-dot terminal theme swatch + chevron
            HStack(spacing: 10) {
                ThemeSwatchDotsView(preset: host.themePreset, dotSize: 13)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.textMuted)
            }
        }
        .contentShape(Rectangle())
    }
}
