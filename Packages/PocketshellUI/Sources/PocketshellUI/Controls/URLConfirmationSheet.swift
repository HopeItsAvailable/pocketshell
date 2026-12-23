import SwiftUI
import UIKit

/// Safe confirmation sheet presented before opening a reconstructed terminal URL in Safari.
/// Displays long multi-line wrapped URLs cleanly in scrollable monospace with Open, Copy, and Cancel.
public struct URLConfirmationSheet: View {
    public let payload: URLConfirmationPayload
    public let onOpenInBrowser: (URL) -> Void
    public let onCopyLink: ((URL) -> Void)?
    public let onCancel: () -> Void

    @State private var didCopy = false

    public init(
        payload: URLConfirmationPayload,
        onOpenInBrowser: @escaping (URL) -> Void,
        onCopyLink: ((URL) -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.payload = payload
        self.onOpenInBrowser = onOpenInBrowser
        self.onCopyLink = onCopyLink
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 18) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ObsidianTheme.mintAccent.opacity(0.14))
                        .frame(width: 44, height: 44)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(ObsidianTheme.mintAccent.opacity(0.4), lineWidth: 1)
                        )

                    Image(systemName: "link")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(ObsidianTheme.mintAccent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Open Link?")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(ObsidianTheme.textPrimary)

                    HStack(spacing: 6) {
                        Text(payload.schemeDisplay)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(ObsidianTheme.mintAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(ObsidianTheme.mintAccent.opacity(0.15))
                            )

                        Text(payload.hostDisplay)
                            .font(ObsidianTheme.captionFont)
                            .foregroundStyle(ObsidianTheme.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer()
            }

            if payload.isWrappedAcrossLines {
                HStack(spacing: 6) {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.mintAccent)

                    Text("Reconstructed from multiple wrapped terminal lines")
                        .font(ObsidianTheme.captionFont)
                        .foregroundStyle(ObsidianTheme.textSecondary)

                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .obsidianCard(cornerRadius: 10, fill: ObsidianTheme.elevatedSurface)
            }

            // Full wrapped URL preview
            ScrollView {
                Text(payload.displayURLString)
                    .font(ObsidianTheme.monoCodeFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(minHeight: 76, maxHeight: 200)
            .obsidianCard(cornerRadius: 14, fill: ObsidianTheme.surface)

            // Action Buttons
            VStack(spacing: 10) {
                Button {
                    guard payload.isBrowserOpenable else { return }
                    onOpenInBrowser(payload.url)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "safari.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Open in Browser")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(payload.isBrowserOpenable ? ObsidianTheme.background : ObsidianTheme.textMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(payload.isBrowserOpenable ? ObsidianTheme.mintAccent : ObsidianTheme.elevatedSurface)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!payload.isBrowserOpenable)

                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = payload.displayURLString
                        onCopyLink?(payload.url)
                        withAnimation(.easeOut(duration: 0.16)) {
                            didCopy = true
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 14, weight: .semibold))
                            Text(didCopy ? "Copied" : "Copy Link")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundStyle(didCopy ? ObsidianTheme.mintAccent : ObsidianTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .obsidianCard(
                            cornerRadius: 12,
                            fill: ObsidianTheme.elevatedSurface,
                            borderColor: didCopy ? ObsidianTheme.mintAccent.opacity(0.55) : ObsidianTheme.border
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        onCancel()
                    } label: {
                        Text("Cancel")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ObsidianTheme.coralAccent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .obsidianCard(
                                cornerRadius: 12,
                                fill: ObsidianTheme.elevatedSurface,
                                borderColor: ObsidianTheme.border
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ObsidianTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
