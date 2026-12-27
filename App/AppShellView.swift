import Observation
import PocketshellCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
private final class HostKeyPrompter {
    var pendingChallenge: HostKeyChallenge?
    private var continuation: CheckedContinuation<HostKeyTrustDecision, Never>?

    func prompt(for challenge: HostKeyChallenge) async -> HostKeyTrustDecision {
        reset()
        pendingChallenge = challenge

        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled {
                    if pendingChallenge?.id == challenge.id {
                        pendingChallenge = nil
                    }
                    cont.resume(returning: .reject)
                    return
                }
                self.continuation = cont
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolve(.reject, for: challenge.id)
            }
        }
    }

    func resolve(_ decision: HostKeyTrustDecision, for challengeID: UUID) {
        guard pendingChallenge?.id == challengeID else { return }
        pendingChallenge = nil
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(returning: decision)
    }

    func reset() {
        pendingChallenge = nil
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(returning: .reject)
    }
}

/// Minimal compilable SwiftUI shell wiring `PocketshellCore` presets, Keychain Ed25519 key copy,
/// `CitadelSSHClient`, `SwiftTermHostView`, foreground reconnect checks, TOFU host-key confirmation,
/// and URL confirmation.
struct AppShellView: View {
    private let hostStore: KeychainHostStore

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var hosts: [HostProfile] = []
    @State private var selectedHost: HostProfile?
    @State private var sessionController: TerminalSessionController
    @State private var hostKeyPrompter: HostKeyPrompter
    @State private var terminalBridge = TerminalViewBridge()
    @State private var pendingURLMatch: DetectedURLMatch?
    @State private var activeSessionTask: Task<Void, Never>?
    @State private var lifecycleAttemptID: UInt64 = 0
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    private let palette = TerminalThemePalette.obsidianMint

    init(hostStore: KeychainHostStore) {
        self.hostStore = hostStore
        let prompter = HostKeyPrompter()
        let client = CitadelSSHClient(
            hostStore: hostStore,
            onHostKeyChallenge: { challenge in
                await prompter.prompt(for: challenge)
            }
        )
        _hostKeyPrompter = State(initialValue: prompter)
        _sessionController = State(initialValue: TerminalSessionController(transport: client))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(palette.background).ignoresSafeArea()

                if let activeHost = selectedHost {
                    terminalSessionView(for: activeHost)
                } else {
                    connectionsListView
                }
            }
            .navigationTitle(selectedHost?.name ?? "Pocketshell")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedHost != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Hosts") {
                            lifecycleAttemptID &+= 1
                            let disconnectAttempt = lifecycleAttemptID
                            activeSessionTask?.cancel()
                            hostKeyPrompter.reset()
                            terminalBridge.reset()
                            errorMessage = nil
                            selectedHost = nil
                            activeSessionTask = Task {
                                defer {
                                    if lifecycleAttemptID == disconnectAttempt {
                                        activeSessionTask = nil
                                    }
                                }
                                guard lifecycleAttemptID == disconnectAttempt else { return }
                                await sessionController.disconnect()
                            }
                        }
                        .foregroundStyle(Color(palette.accent))
                    }
                }
            }
        }
        .onAppear {
            loadInitialHosts()
            sessionController.setOutputHandler { data in
                terminalBridge.feed(data)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active, selectedHost != nil else { return }
            guard sessionController.state != .connecting && sessionController.state != .reconnecting else { return }
            guard activeSessionTask == nil else { return }
            lifecycleAttemptID &+= 1
            let attemptID = lifecycleAttemptID
            activeSessionTask = Task {
                defer {
                    if lifecycleAttemptID == attemptID {
                        hostKeyPrompter.reset()
                        activeSessionTask = nil
                    }
                }
                let didReconnect = await sessionController.handleSceneDidBecomeActive()
                if didReconnect && lifecycleAttemptID == attemptID {
                    errorMessage = nil
                }
            }
        }
        .alert(
            "Open Link?",
            isPresented: Binding(
                get: { pendingURLMatch != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingURLMatch = nil
                    }
                }
            ),
            presenting: pendingURLMatch
        ) { match in
            Button("Open in Browser") {
                openURL(match.url)
                pendingURLMatch = nil
            }
            Button("Copy Link") {
                #if canImport(UIKit)
                UIPasteboard.general.string = match.url.absoluteString
                #endif
                pendingURLMatch = nil
            }
            Button("Cancel", role: .cancel) {
                pendingURLMatch = nil
            }
        } message: { match in
            Text(match.displayString)
        }
        .alert(
            hostKeyPrompter.pendingChallenge?.isMismatch == true
                ? "Host Key Changed"
                : "Verify Host Key",
            isPresented: Binding(
                get: { hostKeyPrompter.pendingChallenge != nil },
                set: { isPresented in
                    if !isPresented, let id = hostKeyPrompter.pendingChallenge?.id {
                        hostKeyPrompter.resolve(.reject, for: id)
                    }
                }
            ),
            presenting: hostKeyPrompter.pendingChallenge
        ) { challenge in
            if challenge.isMismatch {
                Button("Replace & Trust Key", role: .destructive) {
                    hostKeyPrompter.resolve(.trustAndSave, for: challenge.id)
                }
                Button("Reject Connection", role: .cancel) {
                    hostKeyPrompter.resolve(.reject, for: challenge.id)
                }
            } else {
                Button("Trust & Connect") {
                    hostKeyPrompter.resolve(.trustAndSave, for: challenge.id)
                }
                Button("Cancel", role: .cancel) {
                    hostKeyPrompter.resolve(.reject, for: challenge.id)
                }
            }
        } message: { challenge in
            Text(hostKeyChallengeMessage(for: challenge))
        }
    }

    // MARK: - Connections Home

    private var connectionsListView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("CONNECTIONS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                ForEach(hosts) { host in
                    hostCard(host)
                }

                if let statusBanner {
                    Text(statusBanner)
                        .font(.footnote)
                        .foregroundStyle(Color(palette.accent))
                        .padding(.top, 4)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.top, 4)
                }
            }
            .padding(16)
        }
    }

    private func hostCard(_ host: HostProfile) -> some View {
        let hostTheme = TerminalThemePalette.preset(id: host.themeID)

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                connect(to: host)
            } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(palette.background))
                        .frame(width: 40, height: 40)
                        .overlay {
                            Image(systemName: "terminal")
                                .foregroundStyle(Color(palette.accent))
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.name)
                            .font(.headline)
                            .foregroundStyle(Color(palette.foreground))
                        Text(host.endpointDisplay)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    HStack(spacing: 4) {
                        ForEach(Array(hostTheme.swatchColors.enumerated()), id: \.offset) { _, swatch in
                            Circle()
                                .fill(Color(swatch))
                                .frame(width: 7, height: 7)
                        }
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if case .generatedEd25519(let keyID) = host.authMethod {
                HStack {
                    Text(host.startupCommand.map { "Key · startup: \($0)" } ?? "Key · Plain shell")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy Public Key") {
                        copyOrGeneratePublicKey(keyID: keyID, hostName: host.name)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(palette.accent))
                }
            }
        }
        .padding(14)
        .background(Color(palette.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(palette.border), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Active Terminal

    private func terminalSessionView(for host: HostProfile) -> some View {
        let hostTheme = TerminalThemePalette.preset(id: host.themeID)

        return VStack(spacing: 0) {
            if !sessionController.state.isConnected || errorMessage != nil {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Text(sessionController.state.statusDescription)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color(palette.foreground))
                        Spacer()
                        if case .disconnected = sessionController.state {
                            Button("Reconnect") {
                                connect(to: host)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(palette.accent))
                        } else if case .failed = sessionController.state {
                            Button("Retry") {
                                connect(to: host)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(palette.accent))
                        }
                    }
                    if let errorMessage, sessionController.state != .failed(errorMessage) {
                        Text(errorMessage)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(palette.surface))
            }

            SwiftTermHostView(
                bridge: terminalBridge,
                theme: hostTheme,
                onSendData: { data in
                    sessionController.enqueueSend(data)
                },
                onResize: { size in
                    sessionController.enqueueResize(to: size)
                },
                onURLTap: { match in
                    pendingURLMatch = match
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    // MARK: - Actions

    private func hostKeyChallengeMessage(for challenge: HostKeyChallenge) -> String {
        switch challenge.kind {
        case .unknownHost:
            return """
            First connection to \(challenge.hostname):\(challenge.port).
            Key type: \(challenge.algorithm)
            SHA-256: \(challenge.fingerprintSHA256)

            Trust this host key and save it to Keychain?
            """
        case .hostKeyMismatch(let previousFingerprint, let previousAlgorithm):
            return """
            WARNING: The host key for \(challenge.hostname):\(challenge.port) has changed. Someone could be intercepting this connection.

            Saved (\(previousAlgorithm)):
            \(previousFingerprint)

            Presented (\(challenge.algorithm)):
            \(challenge.fingerprintSHA256)
            """
        }
    }

    private func loadInitialHosts() {
        do {
            hosts = try hostStore.seedDefaultPresetsIfEmpty()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func connect(to host: HostProfile) {
        lifecycleAttemptID &+= 1
        let attemptID = lifecycleAttemptID
        activeSessionTask?.cancel()
        activeSessionTask = nil
        hostKeyPrompter.reset()
        errorMessage = nil

        do {
            if case .generatedEd25519(let keyID) = host.authMethod,
               try hostStore.loadPrivateKeyMaterial(keyID: keyID) == nil {
                _ = try hostStore.generateEd25519KeyPair(keyID: keyID, comment: "pocketshell")
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let isSwitchingHosts = selectedHost?.id != host.id
        if isSwitchingHosts {
            terminalBridge.reset()
        } else {
            terminalBridge.clearPendingOutput()
        }

        selectedHost = host
        let initialSize = terminalBridge.currentSize()

        activeSessionTask = Task {
            defer {
                if lifecycleAttemptID == attemptID {
                    hostKeyPrompter.reset()
                    activeSessionTask = nil
                }
            }
            do {
                try await sessionController.connect(to: host, initialSize: initialSize)
            } catch is CancellationError {
            } catch {
                if lifecycleAttemptID == attemptID {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func copyOrGeneratePublicKey(keyID: String, hostName: String) {
        do {
            let publicKey: String
            if let existing = try hostStore.loadOpenSSHPublicKey(keyID: keyID) {
                publicKey = existing
            } else {
                publicKey = try hostStore.generateEd25519KeyPair(keyID: keyID, comment: "pocketshell")
                    .openSSHPublicKey
            }
            #if canImport(UIKit)
            UIPasteboard.general.string = publicKey
            #endif
            statusBanner = "Copied Ed25519 public key for \(hostName)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension Color {
    init(_ rgb: RGBColor) {
        self.init(
            red: Double(rgb.r) / 255.0,
            green: Double(rgb.g) / 255.0,
            blue: Double(rgb.b) / 255.0
        )
    }
}
