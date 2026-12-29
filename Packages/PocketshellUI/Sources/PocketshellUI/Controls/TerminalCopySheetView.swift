import SwiftUI
import UIKit

/// Snapshot payload presented in `TerminalCopySheetView` for effortless 1-finger text selection
/// and clipboard copying across both normal shells and mouse-reporting TUIs (`tmux`, `herdr`, `agy`).
public struct TerminalCopySnapshotPayload: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let visibleText: String
    public let scrollbackText: String

    public init(
        id: UUID = UUID(),
        title: String = "Copy Terminal Text",
        visibleText: String,
        scrollbackText: String
    ) {
        self.id = id
        self.title = title
        self.visibleText = visibleText
        self.scrollbackText = scrollbackText
    }
}

/// Native iOS selectable terminal copy sheet backed by a read-only `UITextView` so users can
/// select any exact command, URL, or log fragment with 1 finger or copy the full visible screen
/// / recent scrollback in a single tap.
public struct TerminalCopySheetView: View {
    public enum Scope: String, CaseIterable, Identifiable {
        case visible = "Visible Screen"
        case scrollback = "Recent Scrollback"

        public var id: String { rawValue }
    }

    private let payload: TerminalCopySnapshotPayload
    private let fontSize: Double
    private let fontPostScriptName: String?
    private let onDone: () -> Void

    @State private var scope: Scope = .visible
    @State private var copiedBadgeText: String?

    public init(
        payload: TerminalCopySnapshotPayload,
        fontSize: Double = 13.0,
        fontPostScriptName: String? = "JetBrainsMonoNFM-Regular",
        onDone: @escaping () -> Void
    ) {
        self.payload = payload
        self.fontSize = fontSize
        self.fontPostScriptName = fontPostScriptName
        self.onDone = onDone
    }

    private var displayedText: String {
        switch scope {
        case .visible:
            return payload.visibleText.isEmpty ? payload.scrollbackText : payload.visibleText
        case .scrollback:
            return payload.scrollbackText.isEmpty ? payload.visibleText : payload.scrollbackText
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Buffer Scope", selection: $scope) {
                    ForEach(Scope.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if displayedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 28))
                            .foregroundStyle(ObsidianTheme.textMuted)
                        Text("No terminal output captured yet.")
                            .font(ObsidianTheme.bodyFont)
                            .foregroundStyle(ObsidianTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SelectableTerminalTextView(
                        text: displayedText,
                        fontSize: fontSize,
                        fontPostScriptName: fontPostScriptName
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(ObsidianTheme.border, lineWidth: 1)
                    )
                    .padding(.horizontal, 16)
                }

                actionBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .background(ObsidianTheme.background.ignoresSafeArea())
            .navigationTitle(payload.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                        .fontWeight(.semibold)
                        .foregroundStyle(ObsidianTheme.mintAccent)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            Button {
                let text = payload.visibleText.isEmpty ? payload.scrollbackText : payload.visibleText
                copyToClipboard(text, label: "Copied Visible")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Copy Visible")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(ObsidianTheme.background)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ObsidianTheme.mintAccent)
                )
            }
            .buttonStyle(.plain)
            .disabled(payload.visibleText.isEmpty && payload.scrollbackText.isEmpty)

            Button {
                let text = payload.scrollbackText.isEmpty ? payload.visibleText : payload.scrollbackText
                copyToClipboard(text, label: "Copied All")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Copy All")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(ObsidianTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .obsidianCard(cornerRadius: 12, fill: ObsidianTheme.elevatedSurface)
            }
            .buttonStyle(.plain)
            .disabled(payload.visibleText.isEmpty && payload.scrollbackText.isEmpty)
        }
        .overlay(alignment: .top) {
            if let badge = copiedBadgeText {
                Text(badge)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ObsidianTheme.background)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(ObsidianTheme.mintAccent))
                    .offset(y: -38)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    private func copyToClipboard(_ text: String, label: String) {
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.easeOut(duration: 0.16)) {
            copiedBadgeText = label
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            withAnimation(.easeOut(duration: 0.2)) {
                copiedBadgeText = nil
            }
        }
    }
}

/// Native `UITextView` wrapper exposing native iOS 1-finger text selection handles and loupe.
private struct SelectableTerminalTextView: UIViewRepresentable {
    let text: String
    let fontSize: Double
    let fontPostScriptName: String?

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = UIColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1.0)
        textView.textColor = UIColor(red: 0.90, green: 0.93, blue: 0.96, alpha: 1.0)
        textView.tintColor = UIColor(red: 0.431, green: 0.949, blue: 0.651, alpha: 1.0)
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textView.showsVerticalScrollIndicator = true
        textView.alwaysBounceVertical = true
        textView.indicatorStyle = .white
        textView.font = resolvedFont()
        textView.text = text
        scrollToBottom(textView)
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        let desiredFont = resolvedFont()
        if uiView.font != desiredFont {
            uiView.font = desiredFont
        }
        if uiView.text != text {
            uiView.text = text
            scrollToBottom(uiView)
        }
    }

    private func resolvedFont() -> UIFont {
        let clampedSize = CGFloat(min(max(fontSize, 10.0), 22.0))
        if let name = fontPostScriptName, let custom = UIFont(name: name, size: clampedSize) {
            return custom
        }
        return UIFont.monospacedSystemFont(ofSize: clampedSize, weight: .regular)
    }

    private func scrollToBottom(_ textView: UITextView) {
        let length = (textView.text as NSString).length
        guard length > 0 else { return }
        Task { @MainActor in
            textView.scrollRangeToVisible(NSRange(location: max(0, length - 1), length: 1))
        }
    }
}
