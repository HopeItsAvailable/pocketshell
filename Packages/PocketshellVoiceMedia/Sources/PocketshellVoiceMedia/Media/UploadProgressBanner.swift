import SwiftUI

/// Compact obsidian/mint upload progress banner with explicit dismissible coral error bar on SFTP failure.
public struct UploadProgressBanner: View {
    internal enum AccessibilityID {
        static let converting = "media.upload.converting"
        static let uploading = "media.upload.uploading"
        static let succeeded = "media.upload.succeeded"
        static let failed = "media.upload.failed"
        static let dismiss = "media.upload.dismiss"
    }

    internal static let dismissAccessibilityLabel = "Dismiss upload banner"

    @Bindable private var coordinator: MediaUploadCoordinator

    public init(coordinator: MediaUploadCoordinator) {
        self.coordinator = coordinator
    }

    internal var activeAccessibilityIdentifier: String? {
        switch coordinator.state {
        case .idle:
            return nil
        case .converting:
            return AccessibilityID.converting
        case .uploading:
            return AccessibilityID.uploading
        case .succeeded:
            return AccessibilityID.succeeded
        case .failed:
            return AccessibilityID.failed
        }
    }

    internal var accessibilitySummary: String? {
        switch coordinator.state {
        case .idle:
            return nil
        case .converting:
            return "Preparing EXIF-safe JPEG…"
        case let .uploading(progress, filename):
            return Self.uploadingAccessibilityLabel(filename: filename, progress: progress)
        case .succeeded:
            return "Image uploaded & path inserted"
        case let .failed(message):
            return Self.failedAccessibilityLabel(message: message)
        }
    }

    internal func performDismiss() {
        coordinator.dismiss()
    }

    private static func clampedProgress(_ progress: Double) -> Double {
        guard progress.isFinite else { return 0 }
        return min(max(progress, 0), 1)
    }

    private static func uploadingAccessibilityLabel(filename: String, progress: Double) -> String {
        let percent = Int((clampedProgress(progress) * 100).rounded())
        return "Uploading \(filename), \(percent) percent"
    }

    private static func failedAccessibilityLabel(message: String) -> String {
        "SFTP upload failed: \(message)"
    }

    public var body: some View {
        Group {
            switch coordinator.state {
            case .idle:
                EmptyView()

            case .converting:
                convertingBanner
                    .transition(.move(edge: .top).combined(with: .opacity))

            case let .uploading(progress, filename):
                uploadingBanner(progress: progress, filename: filename)
                    .transition(.move(edge: .top).combined(with: .opacity))

            case let .succeeded(injectedPath):
                succeededBanner(injectedPath: injectedPath)
                    .transition(.move(edge: .top).combined(with: .opacity))

            case let .failed(message):
                failedBanner(message: message)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: coordinator.state)
    }

    private var convertingBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .tint(VoiceMediaTheme.mintAccent)
                .controlSize(.small)

            Text("Preparing EXIF-safe JPEG…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(VoiceMediaTheme.primaryText)

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .bannerChrome(borderColor: VoiceMediaTheme.hairlineBorder)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preparing EXIF-safe JPEG…")
        .accessibilityIdentifier(AccessibilityID.converting)
    }

    private func uploadingBanner(progress: Double, filename: String) -> some View {
        let clamped = Self.clampedProgress(progress)
        let percent = Int((clamped * 100).rounded())

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VoiceMediaTheme.mintAccent)

                Text(filename)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(VoiceMediaTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 6)

                Text("\(percent)%")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(VoiceMediaTheme.mintAccent)
            }

            ProgressView(value: clamped, total: 1.0)
                .progressViewStyle(.linear)
                .tint(VoiceMediaTheme.mintAccent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .bannerChrome(borderColor: VoiceMediaTheme.mintAccent.opacity(0.35))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.uploadingAccessibilityLabel(filename: filename, progress: progress))
        .accessibilityIdentifier(AccessibilityID.uploading)
    }

    private func succeededBanner(injectedPath: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(VoiceMediaTheme.mintAccent)

            VStack(alignment: .leading, spacing: 2) {
                Text("Image uploaded & path inserted")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(VoiceMediaTheme.primaryText)

                Text(injectedPath.trimmingCharacters(in: .whitespaces))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(VoiceMediaTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AccessibilityID.succeeded)

            Spacer(minLength: 4)

            dismissButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .bannerChrome(borderColor: VoiceMediaTheme.mintAccent.opacity(0.45))
    }

    private func failedBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(VoiceMediaTheme.coralAccent)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("SFTP upload failed")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(VoiceMediaTheme.coralAccent)

                Text(message)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(VoiceMediaTheme.primaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.failedAccessibilityLabel(message: message))
            .accessibilityIdentifier(AccessibilityID.failed)

            Spacer(minLength: 4)

            dismissButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .bannerChrome(borderColor: VoiceMediaTheme.coralAccent.opacity(0.6))
    }

    private var dismissButton: some View {
        Button {
            performDismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(VoiceMediaTheme.secondaryText)
                .frame(width: 24, height: 24)
                .background(Circle().fill(VoiceMediaTheme.controlFill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.dismissAccessibilityLabel)
        .accessibilityIdentifier(AccessibilityID.dismiss)
    }
}

private extension View {
    func bannerChrome(borderColor: Color) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(VoiceMediaTheme.elevatedSurface.opacity(0.9))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.38), radius: 12, x: 0, y: 6)
    }
}
