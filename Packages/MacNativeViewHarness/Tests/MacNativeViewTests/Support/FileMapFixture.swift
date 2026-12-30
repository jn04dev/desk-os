import DeskCore
import Foundation

// A real `DeskStore` over a made-up server, for the File Map tests of both apps (JND-188). The iOS harness
// links to this file.

enum FileMapFixture {
    static let root = "/Users/demo/scratch"

    static let reports = (1...9).map { "reports/2026-11-0\($0)-night-run-\($0).md" }
    /// Path below the project folder, by project. Real shapes: long names, index.html pages, deep folders.
    static let files: [(project: String, paths: [String])] = [
        ("desk", reports + [
            "prototypes/gantt-board/index.html", "specs/SPC - File Map.md", "specs/SPC - Deferred Approvals.md",
            "BURNDOWN.md", "decisions/DEC - One Window Layout.md", "handovers/server-lead/HANDOVER.md",
        ]),
        ("vitality-grove", [
            "reports/2026-12-12-vg-masterplan-wave2/index.html", "decks/investor-story-mobile/index.html",
            "specs/SPC - Investor Data Room With A Rather Long Name For A Card.md", "trackers/deck-slide-checklist.xlsx",
            "decisions/DEC - Photoreal Over Stylised 3D.md",
        ]),
        ("mgh", ["reports/december-progress-report.pdf", "handovers/raise-console/HANDOVER.md"]),
        ("a-project-with-a-very-long-folder-name-2026", ["landing.html", "specs/areas.md"]),
        ("flora", ["reports/menu.md"]),
    ]

    static func path(_ file: String, in project: String = "desk") -> String { "\(root)/\(project)/\(file)" }

    /// The answer of `GET /api/files/index`. The first report is the newest file, and pinned. `search` as the
    /// server does it: every file with the text in its project, folder or name.
    static func index(search: String = "") throws -> Data {
        let now = Date().timeIntervalSince1970 * 1000
        var items: [[String: Any]] = [], age = 0
        for (project, paths) in files {
            for path in paths {
                age += 1
                guard search.isEmpty || "\(project)/\(path)".localizedCaseInsensitiveContains(search) else { continue }
                let isPinned = path == reports[0], name = (path as NSString).lastPathComponent
                let kind = ["html": "html", "pdf": "pdf", "xlsx": "spreadsheet"][(name as NSString).pathExtension] ?? "markdown"
                items.append([
                    "id": "\(project)/\(path)", "path": self.path(path, in: project), "name": name, "project": project, "kind": kind,
                    "sizeBytes": 2048, "mtimeMs": now - Double(age - 1) * 5 * 3_600_000 - 60_000, "pinned": isPinned,
                    "pinKind": isPinned ? "file" : NSNull(), "sourceRoot": "scratch",
                ])
            }
        }
        return try JSONSerialization.data(withJSONObject: [
            "ok": true, "generatedAt": now, "totalCount": items.count, "items": items, "rootsScanned": [root],
            "projects": files.map { ["name": $0.project, "count": $0.paths.count] },
            "pins": [["id": "p1", "targetType": "file", "target": path(reports[0]), "createdAt": "2026-12-01T10:00:00Z"]],
        ])
    }

    /// An index the size of a real Mac's at its largest (JND-210): 545 projects and 10,000 files, all of them in
    /// one answer.
    static func largeIndex() throws -> Data {
        let now = Date().timeIntervalSince1970 * 1000, projects = 545, files = 10_000
        var counts: [String: Int] = [:]
        let items: [[String: Any]] = (0..<files).map { number in
            let name = "night-run-\(number).md", project = String(format: "project-%03d", number % projects)
            counts[project, default: 0] += 1
            return [
                "id": "\(number)", "path": path("reports/\(name)", in: project), "name": name, "project": project,
                "kind": "markdown", "sizeBytes": 2048, "mtimeMs": now - Double(number) * 60_000 - 60_000, "sourceRoot": "scratch",
            ]
        }
        return try JSONSerialization.data(withJSONObject: [
            "ok": true, "generatedAt": now, "totalCount": files, "items": items, "rootsScanned": [root],
            "projects": counts.keys.sorted().map { ["name": $0, "count": counts[$0] ?? 0] },
        ])
    }

    /// A paired store whose Files are `index()`, with a new and empty arrangement.
    @MainActor
    static func store(
        _ server: some HTTPTransport, at address: String = "https://desk.example.ts.net/", sockets: any DeskWebSocketFactory = NoSockets()
    ) async throws -> DeskStore {
        let defaults = UserDefaults(suiteName: "FileMapViews-\(UUID().uuidString)")!
        let auth = DeskAuthManager(secretStore: MemorySecrets(), hardwareKeyStore: NoKeys())
        try await auth.savePairing(
            serverURL: URL(string: address)!, bearerToken: "test", localUnlockSecret: nil,
            device: PairedDeviceSummary(id: "dev-1", label: "Test", pairedAt: 1000, lastUsedAt: 1000, expiresAt: 9_999_999_999_000)
        )
        return DeskStore(auth: auth, transport: server, wsFactory: sockets, audioEngine: SilentEngine(), defaults: defaults)
    }
}

/// Answers every request at once.
final class FileMapServer: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var locked = false
    private let isLarge: Bool

    /// `isLarge` answers with `FileMapFixture.largeIndex`.
    init(isLarge: Bool = false) { self.isLarge = isLarge }

    /// The Mac ends private access.
    func lockFiles() { lock.withLock { locked = true } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let isLocked = lock.withLock { locked }, isIndex = request.url?.path == "/api/files/index"
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
        let search = query?.first { $0.name == "q" }?.value ?? ""
        let body = switch (isIndex, isLocked) {
        case (true, false): try isLarge ? FileMapFixture.largeIndex() : FileMapFixture.index(search: search)
        case (true, true): Data(#"{"ok":false,"locked":true}"#.utf8)
        default: Data(#"{"ok":true}"#.utf8)
        }
        let status = isIndex && isLocked ? 423 : 200
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
    }

    func download(
        for request: URLRequest, to destinationURL: URL, progress: (@Sendable (Double) -> Void)?
    ) async throws -> (Data?, HTTPURLResponse) {
        throw URLError(.unsupportedURL)
    }
}

private final class MemorySecrets: DeskSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DeskSecretKey: Data] = [:]

    func save(_ data: Data, for key: DeskSecretKey) { lock.withLock { values[key] = data } }
    func load(for key: DeskSecretKey, biometricPrompt: String?) -> Data? { lock.withLock { values[key] } }
    func delete(for key: DeskSecretKey) { lock.withLock { values[key] = nil } }
    func deleteAll() { lock.withLock { values = [:] } }
}

private struct NoKeys: DeskHardwareKeyStore {
    func generateFreshKeyBundle() -> DeskDeviceKeyBundle { .unavailable }
    func stageFreshKeyBundle(claimId: UUID) -> DeskDeviceKeyBundle { .unavailable }
    func commitStagedKeyBundle(claimId: UUID) {}
    func syncActiveClaimId(_ claimId: UUID?) {}
    func activeClaimId() -> UUID? { nil }
    func hasKey(for kind: DeskHardwareKeyKind) -> Bool { false }
    func sign(
        payload: Data, with kind: DeskHardwareKeyKind, biometricPrompt: String?, biometricReuseDuration: TimeInterval?,
        expectedBiometricSessionEpoch: UInt64?
    ) throws -> Data { throw CancellationError() }
    func currentBiometricSessionEpoch() -> UInt64 { 0 }
    func invalidateBiometricSession() {}
    func deleteAllKeys() {}
}

private struct NoSockets: DeskWebSocketFactory {
    private struct Closed: DeskWebSocketTaskProtocol {
        var closeCodeValue: Int { 1001 }
        func resume() {}
        func sendText(_ text: String) async throws { throw URLError(.notConnectedToInternet) }
        func sendData(_ data: Data) async throws { throw URLError(.notConnectedToInternet) }
        func receive() async throws -> WebSocketIncomingMessage { throw URLError(.notConnectedToInternet) }
        func close(code: Int, reason: String?) {}
    }

    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol { Closed() }
}

private final class SilentEngine: AudioDuplexEngine {
    func start(
        inputSampleRate: Int, onMicPCM16: @escaping @Sendable (Data, Float) -> Void,
        onInterruptionChanged: @escaping @Sendable (Bool) -> Void
    ) async throws {}
    func setMuted(_ muted: Bool) {}
    func enqueuePlayback(pcm16: Data, sampleRate: Int) {}
    func flushPlaybackForBargeIn() {}
    func stop() {}
}
