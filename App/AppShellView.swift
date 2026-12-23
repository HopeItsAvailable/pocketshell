import PocketshellCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Minimal compilable SwiftUI shell wiring `PocketshellCore` presets, Keychain Ed25519 key copy,
/// `CitadelSSHClient`, `SwiftTermHostView`, foreground reconnect checks, and URL confirmation.
struct AppShellView: View {
    private let hostStore: KeychainHostStore

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var hosts: [HostProfile] = []
    @State private var selectedHost: HostProfile?
    @State private var sessionController: TerminalSessionController
    @State private var terminalBridge = TerminalViewBridge()
    @State private var pendingURLMatch: DetectedURLMatch?
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    private let palette = TerminalThemePalette.obsidianMint

    init(hostStore: KeychainHostStore) {
        self.hostStore = hostStore
        let client = CitadelSSHClient(hostStore: hostStore)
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
                            Task {
                                await sessionController.disconnect()
                                selectedHost = nil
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
            Task {
                await sessionController.handleSceneDidBecomeActive()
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
            if !sessionController.state.isConnected {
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
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(palette.surface))
            }

            SwiftTermHostView(
                bridge: terminalBridge,
                theme: hostTheme,
                onSendData: { data in
                    Task {
                        try? await sessionController.send(data)
                    }
                },
                onResize: { size in
                    Task {
                        try? await sessionController.resize(to: size)
                    }
                },
                onURLTap: { match in
                    pendingURLMatch = match
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    // MARK: - Actions

    private func loadInitialHosts() {
        do {
            hosts = try hostStore.seedDefaultPresetsIfEmpty()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func connect(to host: HostProfile) {
        errorMessage = nil
        selectedHost = host
        let initialSize = terminalBridge.currentSize()

        Task {
            do {
                if case .generatedEd25519(let keyID) = host.authMethod,
                   try hostStore.loadPrivateKeyMaterial(keyID: keyID) == nil {
                    _ = try hostStore.generateEd25519KeyPair(keyID: keyID, comment: "pocketshell")
                }
                try await sessionController.connect(to: host, initialSize: initialSize)
            } catch {
                errorMessage = error.localizedDescription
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
