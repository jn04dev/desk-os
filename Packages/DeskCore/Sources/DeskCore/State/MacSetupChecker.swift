import Foundation
import Observation

/// What the setup check asks of this Mac. The app looks for programs; the tests answer for it.
public protocol MacSetupProbing: Sendable {
    /// The names out of `names` that can be started on this Mac.
    func installedPrograms(_ names: [String]) async -> Set<String>
    func hasServerFolder() async -> Bool
}

/// Runs the setup check and holds its latest result (JND-203).
///
/// It only reads. It opens no window and never touches the pairing or a voice call.
@MainActor
@Observable
public final class MacSetupChecker {
    public private(set) var report: MacSetupReport?
    public private(set) var isChecking = false
    /// About the other Mac this one is paired with, when it could also run the agents itself. The setup shows this
    /// in place of `report`, because the agents are over there.
    public private(set) var otherMacReport: MacSetupReport?
    public private(set) var isConnecting = false
    /// Why the last try to connect to this Mac failed.
    public private(set) var connectProblem: String?

    public let host: MacCPUArchitecture
    public var role: MacHostRole { DeskBackendArchitecture.role(of: host) }

    @ObservationIgnored private let store: DeskStore
    @ObservationIgnored private let probe: any MacSetupProbing

    static let localServerURL = URL(string: "http://127.0.0.1:8765/")!

    @ObservationIgnored private let hasBuiltInServer: @MainActor () -> Bool
    /// Counts the looks, so that an older one never replaces the result of a newer one.
    @ObservationIgnored private var round = 0

    public init(
        store: DeskStore, probe: any MacSetupProbing, host: MacCPUArchitecture = DeskBackendArchitecture.currentHost,
        hasBuiltInServer: @escaping @MainActor () -> Bool = { false }
    ) {
        self.store = store
        self.probe = probe
        self.host = host
        self.hasBuiltInServer = hasBuiltInServer
    }

    /// The check that starts by itself on the first screen. During a call it waits for the person to ask.
    public func checkOnFirstRun() async {
        guard report == nil, !store.isPaired, !store.voice.isOpen else { return }
        await check()
    }

    public func check() async {
        guard !isChecking else { return }
        await look()
    }

    private func look() async {
        round += 1
        let mine = round
        isChecking = true
        defer { if mine == round { isChecking = false } }
        let result = switch role {
        case .hub: MacSetupReport(hub: await hubFacts())
        case .remoteClient: MacSetupReport(remote: await remoteFacts())
        }
        let other = role == .hub && store.remoteHubName != nil ? MacSetupReport(remote: await remoteFacts()) : nil
        // A closed window ends its requests, which then look like a server that does not answer.
        guard !Task.isCancelled, mine == round else { return }
        report = result
        otherMacReport = other
    }

    /// The setup's one button: starts the built-in server where there is one, connects Desk to this Mac, and looks again.
    /// - Parameter prepare: `EmbeddedBackendManager.prepareToConnect`.
    public func connectThisMac(label: String, prepare: @MainActor (URL) async throws -> Void) async {
        guard !isConnecting, !store.isPaired else { return }
        isConnecting = true
        connectProblem = nil
        defer { isConnecting = false }
        do {
            try await prepare(Self.localServerURL)
            try await store.connectLocalLoopback(serverURLText: Self.localServerURL.absoluteString, deviceLabel: label)
        } catch {
            // Stopped is not failed.
            if !(error is CancellationError), !Task.isCancelled { connectProblem = error.localizedDescription }
        }
        // Also while an earlier look is under way: that one began before this Mac was connected.
        await look()
    }

    private func hubFacts() async -> MacHubFacts {
        let herdr = "herdr"
        async let server = localServer()
        async let hasServerFolder = probe.hasServerFolder()
        async let programs = probe.installedPrograms([herdr] + AgentCLI.allCases.map(\.executableName))
        let found = await programs
        return MacHubFacts(
            server: await server,
            hasServerFolder: await hasServerFolder,
            hasHerdr: found.contains(herdr),
            agents: Set(AgentCLI.allCases.filter { found.contains($0.executableName) }),
            hasBuiltInServer: hasBuiltInServer()
        )
    }

    private func localServer() async -> MacHubFacts.Server {
        do {
            let health = try await store.api.health(baseURL: Self.localServerURL)
            guard health.ok, health.portKind == .local else { return .otherProgram }
            return .answers(herdrOnline: health.herdrOnline, backendMode: health.backendMode, embeddedHerdr: health.embeddedHerdr)
        } catch DeskAPIError.network {
            return .silent
        } catch {
            return .otherProgram
        }
    }

    private func remoteFacts() async -> MacRemoteFacts {
        guard store.isPaired else { return .notPaired }
        let hub = store.remoteHubName ?? Self.localServerURL.host ?? ""
        guard let health = try? await store.api.health(), health.ok else { return .silent(hub: hub) }
        return .answers(hub: hub)
    }
}
