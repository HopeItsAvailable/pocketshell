import Foundation
import PocketshellUI
import SwiftUI

/// Compact host picker sheet presented when tapping `+` in the terminal tab strip
/// to open an additional concurrent SSH session tab.
struct NewTabHostPickerSheet: View {
    let hosts: [HostCardModel]
    let activeHostID: UUID?
    let onSelectHost: (HostCardModel) -> Void
    let onAddHost: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if hosts.isEmpty {
                    Section {
                        Button(action: onAddHost) {
                            Label("Add New Host", systemImage: "plus.circle.fill")
                                .foregroundStyle(ObsidianTheme.mintAccent)
                        }
                        .listRowBackground(ObsidianTheme.surface)
                    }
                } else {
                    Section {
                        ForEach(hosts) { host in
                            Button {
                                onSelectHost(host)
                            } label: {
                                HStack(spacing: 12) {
                                    HostCardRowView(host: host)

                                    if host.id == activeHostID {
                                        Text("ACTIVE")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(ObsidianTheme.mintAccent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(
                                                Capsule(style: .continuous)
                                                    .fill(ObsidianTheme.mintAccent.opacity(0.14))
                                            )
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(ObsidianTheme.surface)
                            .listRowSeparatorTint(ObsidianTheme.border)
                        }
                    } header: {
                        Text("OPEN NEW SESSION TAB")
                            .font(ObsidianTheme.sectionHeaderFont)
                            .foregroundStyle(ObsidianTheme.textSecondary)
                            .tracking(0.8)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(ObsidianTheme.background)
            .navigationTitle("New Tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .foregroundStyle(ObsidianTheme.textSecondary)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onAddHost) {
                        Image(systemName: "plus")
                            .foregroundStyle(ObsidianTheme.mintAccent)
                    }
                    .accessibilityLabel("Add Host")
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
