import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Injectable clipboard image reader so tests and SwiftUI previews don't depend on global pasteboard state.
public protocol ClipboardImageProvider: Sendable {
    @MainActor var hasImage: Bool { get }
    @MainActor func readImageData() -> Data?
}

/// Default clipboard image reader backed by `UIPasteboard.general`, preserving original encoded bytes when available.
public struct SystemClipboardImageProvider: ClipboardImageProvider {
    static let preferredTypes: [String] = [
        UTType.heic.identifier,
        UTType.jpeg.identifier,
        UTType.png.identifier,
        UTType.tiff.identifier
    ]

    public init() {}

    @MainActor
    public var hasImage: Bool {
        UIPasteboard.general.hasImages
    }

    @MainActor
    public func readImageData() -> Data? {
        let pasteboard = UIPasteboard.general
        return Self.readImageData(
            availableTypes: Set(pasteboard.types),
            readData: { pasteboard.data(forPasteboardType: $0) },
            hasImages: { pasteboard.hasImages },
            readImage: {
                guard let image = pasteboard.image else { return nil }
                return image.pngData() ?? image.jpegData(compressionQuality: 1.0)
            }
        )
    }

    static func readImageData(
        availableTypes: Set<String>,
        readData: (String) -> Data?,
        hasImages: () -> Bool,
        readImage: () -> Data?
    ) -> Data? {
        // Inspect advertised UTIs first and bail on a nil read so a denied iOS paste prompt never re-prompts.
        if let matchedType = preferredTypes.first(where: { availableTypes.contains($0) }) {
            guard let rawData = readData(matchedType), !rawData.isEmpty else {
                return nil
            }
            return rawData
        }

        guard hasImages() else {
            return nil
        }
        guard let fallbackData = readImage(), !fallbackData.isEmpty else {
            return nil
        }
        return fallbackData
    }
}

/// Dark-obsidian 1-Tap Image Upload Intake sheet offering multi-photo Photo Library selection,
/// Camera capture, and automatic Clipboard paste.
public struct MediaIntakeSheet: View {
    public nonisolated static let maxPhotoSelectionCount = 10

    internal enum AccessibilityID {
        static let clipboard = "media.intake.clipboard"
        static let photoLibrary = "media.intake.photoLibrary"
        static let camera = "media.intake.camera"
    }

    private enum PendingCameraOutcome {
        case captured(Data)
        case failed(String)
    }

    @Bindable private var coordinator: MediaUploadCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showingCamera = false
    // Defer parent sheet dismissal to fullScreenCover's onDismiss to avoid an iOS nested-dismissal race.
    @State private var pendingCameraOutcome: PendingCameraOutcome?
    @State private var clipboardHasImage: Bool

    private let clipboardProvider: any ClipboardImageProvider
    private let isCameraAvailableOverride: Bool?

    public init(
        coordinator: MediaUploadCoordinator,
        clipboardProvider: any ClipboardImageProvider = SystemClipboardImageProvider(),
        isCameraAvailable: Bool? = nil
    ) {
        self.coordinator = coordinator
        self.clipboardProvider = clipboardProvider
        self.isCameraAvailableOverride = isCameraAvailable
        self._clipboardHasImage = State(initialValue: clipboardProvider.hasImage)
    }

    private var isCameraAvailable: Bool {
        isCameraAvailableOverride ?? UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    internal var visibleRowIdentifiers: [String] {
        var rows: [String] = []
        if clipboardProvider.hasImage {
            rows.append(AccessibilityID.clipboard)
        }
        rows.append(AccessibilityID.photoLibrary)
        if isCameraAvailable {
            rows.append(AccessibilityID.camera)
        }
        return rows
    }

    internal func performClipboardPaste(onDismiss: () -> Void) {
        guard let data = clipboardProvider.readImageData() else {
            coordinator.reportIntakeFailure("Clipboard no longer contains readable image data.")
            onDismiss()
            return
        }
        onDismiss()
        Task {
            await coordinator.uploadImageData(data)
        }
    }

    internal func performCameraSelection(
        isHardwareCameraAvailable: Bool = UIImagePickerController.isSourceTypeAvailable(.camera),
        onPresentCamera: () -> Void,
        onDismiss: () -> Void
    ) {
        guard isHardwareCameraAvailable else {
            coordinator.reportIntakeFailure("Camera is not available on this device.")
            onDismiss()
            return
        }
        onPresentCamera()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            VStack(spacing: 10) {
                if clipboardHasImage {
                    clipboardActionButton
                }

                photoLibraryPickerButton

                if isCameraAvailable {
                    cameraActionButton
                }
            }

            footerHint
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VoiceMediaTheme.obsidianBackground.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.visible)
        .onAppear {
            clipboardHasImage = clipboardProvider.hasImage
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            clipboardHasImage = clipboardProvider.hasImage
        }
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let picked = newItems
            selectedPhotoItems = []
            Task {
                await handleSelectedPhotoItems(picked)
            }
        }
        .fullScreenCover(isPresented: $showingCamera, onDismiss: {
            handleCameraDismissed()
        }) {
            CameraImagePickerView(
                onCapture: { data in
                    if let data, !data.isEmpty {
                        pendingCameraOutcome = .captured(data)
                    } else {
                        pendingCameraOutcome = .failed("Could not read captured photo from Camera.")
                    }
                    showingCamera = false
                },
                onCancel: {
                    pendingCameraOutcome = nil
                    showingCamera = false
                }
            )
            .ignoresSafeArea()
        }
    }

    private var sheetHeight: CGFloat {
        var rows = 1 // Photo Library is always present
        if clipboardHasImage { rows += 1 }
        if isCameraAvailable { rows += 1 }
        return CGFloat(130 + rows * 68)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Upload Image via SFTP")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(VoiceMediaTheme.primaryText)

                Text(coordinator.configuration.remoteDirectory)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(VoiceMediaTheme.mintAccent.opacity(0.9))
                    .lineLimit(1)
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(VoiceMediaTheme.secondaryText)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(VoiceMediaTheme.controlFill))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close image picker")
        }
    }

    private var clipboardActionButton: some View {
        Button {
            performClipboardPaste(onDismiss: { dismiss() })
        } label: {
            MediaIntakeRow(
                icon: "doc.on.clipboard.fill",
                iconTint: VoiceMediaTheme.mintAccent,
                title: "Paste Image from Clipboard",
                subtitle: "Detected image ready for 1-tap upload",
                highlighted: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.clipboard)
    }

    private var photoLibraryPickerButton: some View {
        PhotosPicker(
            selection: $selectedPhotoItems,
            maxSelectionCount: Self.maxPhotoSelectionCount,
            matching: .images
        ) {
            MediaIntakeRow(
                icon: "photo.on.rectangle.angled",
                iconTint: VoiceMediaTheme.mintAccent,
                title: "Photo Library",
                subtitle: "Select up to \(Self.maxPhotoSelectionCount) photos — EXIF preserved",
                highlighted: false
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.photoLibrary)
    }

    private var cameraActionButton: some View {
        Button {
            performCameraSelection(
                onPresentCamera: { showingCamera = true },
                onDismiss: { dismiss() }
            )
        } label: {
            MediaIntakeRow(
                icon: "camera.fill",
                iconTint: VoiceMediaTheme.primaryText,
                title: "Take Photo",
                subtitle: "Capture directly and insert remote path",
                highlighted: false
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.camera)
    }

    private var footerHint: some View {
        let qualityPercent = Int((coordinator.configuration.conversionOptions.quality * 100).rounded())
        let capText = coordinator.configuration.conversionOptions.maxDimension.map { "max \($0)px" } ?? "full res"
        return Text("JPEG \(qualityPercent)% · \(capText) · auto-inserts escaped remote path")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(VoiceMediaTheme.secondaryText.opacity(0.85))
    }

    private func handleCameraDismissed() {
        guard let outcome = pendingCameraOutcome else { return }
        pendingCameraOutcome = nil

        switch outcome {
        case let .captured(data):
            dismiss()
            Task {
                await coordinator.uploadImageData(data)
            }
        case let .failed(message):
            coordinator.reportIntakeFailure(message)
            dismiss()
        }
    }

    internal func performPhotoBatchUpload(
        _ items: [Data],
        preFailureReasons: [String] = [],
        onDismiss: () -> Void
    ) async {
        onDismiss()
        if items.count == 1 && preFailureReasons.isEmpty {
            await coordinator.uploadImageData(items[0])
        } else if items.isEmpty {
            coordinator.reportIntakeFailure(
                preFailureReasons.first ?? "Could not load raw image data from Photo Library."
            )
        } else {
            await coordinator.uploadImageBatch(
                items,
                preFailedCount: preFailureReasons.count,
                preFailureReasons: preFailureReasons
            )
        }
    }

    private func handleSelectedPhotoItems(_ items: [PhotosPickerItem]) async {
        var loadedData: [Data] = []
        loadedData.reserveCapacity(items.count)
        var loadFailures: [String] = []

        for item in items {
            do {
                if let data = try await item.loadTransferable(type: Data.self), !data.isEmpty {
                    loadedData.append(data)
                } else {
                    loadFailures.append("Could not load raw image data from Photo Library.")
                }
            } catch {
                loadFailures.append("Photo Library error: \(error.localizedDescription)")
            }
        }

        await performPhotoBatchUpload(
            loadedData,
            preFailureReasons: loadFailures,
            onDismiss: { dismiss() }
        )
    }
}

// Explicit nonisolated init is required because PhotosPicker's label closure is nonisolated under Swift 6.
private struct MediaIntakeRow: View {
    let icon: String
    let iconTint: Color
    let title: String
    let subtitle: String
    let highlighted: Bool

    nonisolated init(
        icon: String,
        iconTint: Color,
        title: String,
        subtitle: String,
        highlighted: Bool
    ) {
        self.icon = icon
        self.iconTint = iconTint
        self.title = title
        self.subtitle = subtitle
        self.highlighted = highlighted
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(iconTint)
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            highlighted
                                ? VoiceMediaTheme.mintAccent.opacity(0.16)
                                : VoiceMediaTheme.controlFill
                        )
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VoiceMediaTheme.primaryText)

                Text(subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(VoiceMediaTheme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VoiceMediaTheme.secondaryText.opacity(0.75))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(VoiceMediaTheme.elevatedSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    highlighted
                        ? VoiceMediaTheme.mintAccent.opacity(0.45)
                        : VoiceMediaTheme.hairlineBorder,
                    lineWidth: 1
                )
        )
    }
}

/// UIKit camera capture wrapper. Callers must verify `UIImagePickerController.isSourceTypeAvailable(.camera)` before presenting it.
public struct CameraImagePickerView: UIViewControllerRepresentable {
    private let onCapture: @MainActor (Data?) -> Void
    private let onCancel: @MainActor () -> Void

    public init(
        onCapture: @escaping @MainActor (Data?) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.onCapture = onCapture
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, onCancel: onCancel)
    }

    public func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    @MainActor
    public final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let onCapture: @MainActor (Data?) -> Void
        private let onCancel: @MainActor () -> Void

        init(
            onCapture: @escaping @MainActor (Data?) -> Void,
            onCancel: @escaping @MainActor () -> Void
        ) {
            self.onCapture = onCapture
            self.onCancel = onCancel
        }

        public func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let data = CameraCaptureDataBuilder.extractImageData(from: info)
            onCapture(data)
        }

        public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onCancel()
        }
    }
}

enum CameraCaptureDataBuilder {
    static func extractImageData(from info: [UIImagePickerController.InfoKey: Any]) -> Data? {
        guard let image = info[.originalImage] as? UIImage else {
            return nil
        }

        let metadata = info[.mediaMetadata] as? [String: Any]
        if let cgImage = image.cgImage,
           let encoded = encodePreservingMetadata(
               cgImage: cgImage,
               orientation: exifOrientation(from: image.imageOrientation),
               metadata: metadata
           ) {
            return encoded
        }

        return image.jpegData(compressionQuality: 1.0)
    }

    private static func encodePreservingMetadata(
        cgImage: CGImage,
        orientation: Int,
        metadata: [String: Any]?
    ) -> Data? {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let properties = EXIFPreservingJPEGConverter.sanitizedDestinationProperties(
            from: metadata ?? [:],
            orientation: orientation,
            compressionQuality: 1.0
        )

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    private static func exifOrientation(from orientation: UIImage.Orientation) -> Int {
        switch orientation {
        case .up: return 1
        case .upMirrored: return 2
        case .down: return 3
        case .downMirrored: return 4
        case .leftMirrored: return 5
        case .right: return 6
        case .rightMirrored: return 7
        case .left: return 8
        @unknown default: return 1
        }
    }
}
