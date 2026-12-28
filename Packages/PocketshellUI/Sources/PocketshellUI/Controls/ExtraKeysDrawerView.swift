import SwiftUI
import UIKit

/// Collapsible panel state for `ExtraKeysDrawerView`.
public enum ExtraKeysDrawerPanel: Equatable, Hashable, Sendable {
    case collapsed
    case symbolGrid
    case snippets
}

/// Termius-inspired compact keyboard accessory bar + collapsible 4-column Extra Keys grid (`⊞`)
/// and searchable Snippets drawer (`{}`), styled in Pocketshell's obsidian/mint palette.
public struct ExtraKeysDrawerView: View {
    @Binding private var encoder: QuickKeyEncoder
    @Binding private var activePanel: ExtraKeysDrawerPanel

    private let snippets: [QuickSnippetModel]
    private let hapticsEnabled: Bool
    private let onSendSequence: (String) -> Void
    private let onVoiceTap: () -> Void
    private let onImageTap: () -> Void
    private let onCopyScreenTap: (() -> Void)?
    private let onInsertSnippet: (QuickSnippetModel, Bool) -> Void
    private let onAddSnippet: (QuickSnippetModel) -> Void
    private let onDeleteSnippet: (UUID) -> Void

    @State private var snippetQuery = ""
    @State private var isAddingSnippet = false
    @State private var newSnippetTitle = ""
    @State private var newSnippetCommand = ""

    public init(
        encoder: Binding<QuickKeyEncoder>,
        activePanel: Binding<ExtraKeysDrawerPanel>,
        snippets: [QuickSnippetModel] = QuickSnippetModel.defaults,
        hapticsEnabled: Bool = true,
        onSendSequence: @escaping (String) -> Void,
        onVoiceTap: @escaping () -> Void,
        onImageTap: @escaping () -> Void,
        onCopyScreenTap: (() -> Void)? = nil,
        onInsertSnippet: @escaping (QuickSnippetModel, Bool) -> Void,
        onAddSnippet: @escaping (QuickSnippetModel) -> Void,
        onDeleteSnippet: @escaping (UUID) -> Void
    ) {
        self._encoder = encoder
        self._activePanel = activePanel
        self.snippets = snippets
        self.hapticsEnabled = hapticsEnabled
        self.onSendSequence = onSendSequence
        self.onVoiceTap = onVoiceTap
        self.onImageTap = onImageTap
        self.onCopyScreenTap = onCopyScreenTap
        self.onInsertSnippet = onInsertSnippet
        self.onAddSnippet = onAddSnippet
        self.onDeleteSnippet = onDeleteSnippet
    }

    public var body: some View {
        VStack(spacing: 0) {
            compactAccessoryBar

            switch activePanel {
            case .collapsed:
                EmptyView()
            case .symbolGrid:
                Divider().overlay(ObsidianTheme.border)
                symbolAndModifierGrid
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            case .snippets:
                Divider().overlay(ObsidianTheme.border)
                snippetsDrawer
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(ObsidianTheme.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(ObsidianTheme.border)
                .frame(height: 1)
        }
    }

    // MARK: - Compact Top Accessory Strip

    private var compactAccessoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                iconAccessoryKey(symbol: "mic.fill", accessibility: "Voice input", tint: ObsidianTheme.mintAccent) {
                    triggerLightHaptic()
                    onVoiceTap()
                }

                iconAccessoryKey(symbol: "camera.fill", accessibility: "Upload image", tint: ObsidianTheme.textPrimary) {
                    triggerLightHaptic()
                    onImageTap()
                }

                if let onCopyScreenTap {
                    iconAccessoryKey(symbol: "doc.on.doc", accessibility: "Copy terminal text", tint: ObsidianTheme.textPrimary) {
                        triggerLightHaptic()
                        onCopyScreenTap()
                    }
                }

                barDivider

                textAccessoryKey("Esc") {
                    emit(.escape)
                }

                textAccessoryKey("Tab") {
                    emit(.tab)
                }

                modifierAccessoryKey("Ctrl", isArmed: encoder.isCtrlArmed) {
                    triggerSelectionHaptic()
                    encoder.toggleCtrl()
                }

                modifierAccessoryKey("Alt", isArmed: encoder.isAltArmed) {
                    triggerSelectionHaptic()
                    encoder.toggleAlt()
                }

                barDivider

                iconAccessoryKey(symbol: "arrow.up", accessibility: "Arrow up") {
                    emit(.arrowUp)
                }

                iconAccessoryKey(symbol: "arrow.down", accessibility: "Arrow down") {
                    emit(.arrowDown)
                }

                iconAccessoryKey(symbol: "arrow.left", accessibility: "Arrow left") {
                    emit(.arrowLeft)
                }

                iconAccessoryKey(symbol: "arrow.right", accessibility: "Arrow right") {
                    emit(.arrowRight)
                }

                barDivider

                drawerToggleKey(
                    symbol: "square.grid.2x2",
                    label: nil,
                    isActive: activePanel == .symbolGrid,
                    accessibility: "Toggle symbol and modifier grid"
                ) {
                    togglePanel(.symbolGrid)
                }

                drawerToggleKey(
                    symbol: nil,
                    label: "{}",
                    isActive: activePanel == .snippets,
                    accessibility: "Toggle shell snippets"
                ) {
                    togglePanel(.snippets)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .frame(height: 48)
    }

    private var barDivider: some View {
        Rectangle()
            .fill(ObsidianTheme.border)
            .frame(width: 1, height: 22)
            .padding(.horizontal, 2)
    }

    // MARK: - Expanded 4-Column Symbol & Modifier Grid

    private struct GridKeyItem: Identifiable {
        let id: String
        let label: String
        let key: QuickKey
        let isAccent: Bool

        init(_ label: String, key: QuickKey, isAccent: Bool = false) {
            self.id = label
            self.label = label
            self.key = key
            self.isAccent = isAccent
        }
    }

    private var gridItems: [GridKeyItem] {
        [
            GridKeyItem("^C", key: .ctrlC, isAccent: true),
            GridKeyItem("^D", key: .ctrlD, isAccent: true),
            GridKeyItem("^Z", key: .ctrlZ, isAccent: true),
            GridKeyItem("⇧Tab", key: .shiftTab),

            GridKeyItem("{", key: .character("{")),
            GridKeyItem("}", key: .character("}")),
            GridKeyItem("[", key: .character("[")),
            GridKeyItem("]", key: .character("]")),

            GridKeyItem("|", key: .character("|")),
            GridKeyItem("~", key: .character("~")),
            GridKeyItem("-", key: .character("-")),
            GridKeyItem("/", key: .character("/")),

            GridKeyItem("\\", key: .character("\\")),
            GridKeyItem("`", key: .character("`")),
            GridKeyItem("$", key: .character("$")),
            GridKeyItem("=", key: .character("=")),

            GridKeyItem("Home", key: .home),
            GridKeyItem("End", key: .end),
            GridKeyItem("PgUp", key: .pageUp),
            GridKeyItem("PgDn", key: .pageDown),

            GridKeyItem("F1", key: .f1),
            GridKeyItem("F2", key: .f2),
            GridKeyItem("F3", key: .f3),
            GridKeyItem("F4", key: .f4),

            GridKeyItem("F5", key: .f5),
            GridKeyItem("F6", key: .f6),
            GridKeyItem("F7", key: .f7),
            GridKeyItem("F8", key: .f8)
        ]
    }

    private var symbolAndModifierGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(gridItems) { item in
                    Button {
                        emit(item.key)
                    } label: {
                        Text(item.label)
                            .font(ObsidianTheme.keycapFont)
                            .foregroundStyle(item.isAccent ? ObsidianTheme.mintAccent : ObsidianTheme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .background(
                                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                    .fill(ObsidianTheme.elevatedSurface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                    .strokeBorder(
                                        item.isAccent ? ObsidianTheme.mintAccent.opacity(0.35) : ObsidianTheme.border,
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .frame(maxHeight: 248)
        .background(ObsidianTheme.background.opacity(0.65))
    }

    // MARK: - Expanded Searchable Snippets Drawer

    private var snippetsDrawer: some View {
        let filtered = QuickSnippetModel.filter(snippets, query: snippetQuery)

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ObsidianTheme.textSecondary)

                    TextField("Search snippets…", text: $snippetQuery)
                        .font(ObsidianTheme.bodyFont)
                        .foregroundStyle(ObsidianTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !snippetQuery.isEmpty {
                        Button {
                            snippetQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(ObsidianTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .obsidianCard(cornerRadius: 10, fill: ObsidianTheme.elevatedSurface)

                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        isAddingSnippet.toggle()
                    }
                } label: {
                    Image(systemName: isAddingSnippet ? "xmark" : "plus")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(isAddingSnippet ? ObsidianTheme.coralAccent : ObsidianTheme.background)
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isAddingSnippet ? ObsidianTheme.elevatedSurface : ObsidianTheme.mintAccent)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isAddingSnippet ? ObsidianTheme.coralAccent.opacity(0.5) : Color.clear,
                                    lineWidth: 1
                                )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isAddingSnippet ? "Cancel adding snippet" : "Add snippet")
            }

            if isAddingSnippet {
                addSnippetForm
            }

            if filtered.isEmpty {
                Text(snippets.isEmpty ? "No saved snippets yet." : "No snippets match \"\(snippetQuery)\".")
                    .font(ObsidianTheme.captionFont)
                    .foregroundStyle(ObsidianTheme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filtered) { snippet in
                            snippetRow(snippet)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxHeight: 268)
        .background(ObsidianTheme.background.opacity(0.65))
    }

    private var addSnippetForm: some View {
        let canSave = !newSnippetCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 8) {
            TextField("Title (optional)", text: $newSnippetTitle)
                .font(.system(size: 14))
                .foregroundStyle(ObsidianTheme.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .obsidianCard(cornerRadius: 8, fill: ObsidianTheme.surface)

            HStack(spacing: 8) {
                TextField("Shell command (e.g. git log -n 5)", text: $newSnippetCommand)
                    .font(ObsidianTheme.monoCodeFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .obsidianCard(cornerRadius: 8, fill: ObsidianTheme.surface)

                Button("Save") {
                    let trimmedCmd = newSnippetCommand.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedCmd.isEmpty else { return }
                    let trimmedTitle = newSnippetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let created = QuickSnippetModel(
                        title: trimmedTitle.isEmpty ? trimmedCmd : trimmedTitle,
                        command: trimmedCmd
                    )
                    onAddSnippet(created)
                    newSnippetTitle = ""
                    newSnippetCommand = ""
                    withAnimation(.easeOut(duration: 0.16)) {
                        isAddingSnippet = false
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(canSave ? ObsidianTheme.background : ObsidianTheme.textMuted)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(canSave ? ObsidianTheme.mintAccent : ObsidianTheme.elevatedSurface)
                )
                .disabled(!canSave)
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .obsidianCard(cornerRadius: 12, fill: ObsidianTheme.elevatedSurface)
    }

    private func snippetRow(_ snippet: QuickSnippetModel) -> some View {
        HStack(spacing: 10) {
            Button {
                triggerLightHaptic()
                onInsertSnippet(snippet, false)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snippet.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.textPrimary)
                        .lineLimit(1)

                    Text(snippet.command)
                        .font(ObsidianTheme.monoCodeFont)
                        .foregroundStyle(ObsidianTheme.mintAccent.opacity(0.9))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                triggerLightHaptic()
                onInsertSnippet(snippet, true)
            } label: {
                Image(systemName: "return")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ObsidianTheme.background)
                    .frame(width: 32, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(ObsidianTheme.mintAccent)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Run \(snippet.title)")

            Button {
                triggerLightHaptic()
                onDeleteSnippet(snippet.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ObsidianTheme.textMuted)
                    .frame(width: 28, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete \(snippet.title)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .obsidianCard(cornerRadius: 11, fill: ObsidianTheme.elevatedSurface)
    }

    // MARK: - Keycap Components & Helpers

    private func textAccessoryKey(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(ObsidianTheme.keycapFont)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ObsidianTheme.elevatedSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(ObsidianTheme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func modifierAccessoryKey(_ label: String, isArmed: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(ObsidianTheme.keycapFont)
                .foregroundStyle(isArmed ? ObsidianTheme.background : ObsidianTheme.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isArmed ? ObsidianTheme.mintAccent : ObsidianTheme.elevatedSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isArmed ? ObsidianTheme.mintAccent : ObsidianTheme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isArmed ? [.isButton, .isSelected] : .isButton)
    }

    private func iconAccessoryKey(
        symbol: String,
        accessibility: String,
        tint: Color = ObsidianTheme.textPrimary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ObsidianTheme.elevatedSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(ObsidianTheme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }

    private func drawerToggleKey(
        symbol: String?,
        label: String?,
        isActive: Bool,
        accessibility: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                } else if let label {
                    Text(label)
                        .font(ObsidianTheme.keycapFont)
                }
            }
            .foregroundStyle(isActive ? ObsidianTheme.background : ObsidianTheme.mintAccent)
            .frame(width: 36, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? ObsidianTheme.mintAccent : ObsidianTheme.elevatedSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isActive ? ObsidianTheme.mintAccent : ObsidianTheme.mintAccent.opacity(0.35),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }

    private func emit(_ key: QuickKey) {
        triggerLightHaptic()
        let encoded = encoder.encode(key)
        onSendSequence(encoded)
    }

    private func togglePanel(_ panel: ExtraKeysDrawerPanel) {
        triggerSelectionHaptic()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            activePanel = (activePanel == panel) ? .collapsed : panel
        }
    }

    private func triggerLightHaptic() {
        guard hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func triggerSelectionHaptic() {
        guard hapticsEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }
}
