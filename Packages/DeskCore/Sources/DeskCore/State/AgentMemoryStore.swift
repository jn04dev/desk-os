import Foundation
import Observation

/// What the agent memory screen can show right now.
public enum AgentMemoryStatus: Sendable, Equatable {
    case loading
    case ready
    /// This Desk Server has no agent memory.
    case unsupportedServer
    /// Private local access is locked on this device.
    case locked
    case failed(String)

    /// Title and explanation shown instead of the screen, nil while there is one to show.
    public var notice: (title: String, detail: String)? {
        switch self {
        case .loading, .ready:
            return nil
        case .unsupportedServer:
            return ("Agent memory needs a newer Desk Server", "Update Desk Server to search past sessions")
        case .locked:
            return ("Agent memory is locked", "Unlock local access on your Mac to see past sessions")
        case .failed(let message):
            return ("Agent memory could not be loaded", message)
        }
    }
}

/// State of the agent memory screen, one per `DeskStore`. Holds private history, so it is emptied whenever
/// private access or the pairing ends.
@MainActor
@Observable
public final class AgentMemoryStore {
    public private(set) var status: AgentMemoryStatus = .loading
    public private(set) var stats: AgentMemoryStats?
    public private(set) var settings: AgentMemorySettings?
    public private(set) var isSaving = false
    public private(set) var saveError: String?
    public private(set) var hits: [AgentMemoryHit] = []
    public private(set) var isSearching = false
    public private(set) var searchError: String?
    /// True once the server has answered the text in the search field.
    public private(set) var hasSearched = false
    public private(set) var resetRevision: UInt64 = 0

    public var query = "" {
        didSet { if query != oldValue { search() } }
    }

    @ObservationIgnored private let api: DeskAPIClient
    @ObservationIgnored private let searchDebounce: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration: UInt64 = 0

    public init(api: DeskAPIClient, searchDebounce: Duration = .milliseconds(250)) {
        self.api = api
        self.searchDebounce = searchDebounce
    }

    /// Loads stats and settings, keeping what is on screen until the answers are here.
    public func refresh() async {
        let revision = resetRevision
        do {
            let statsAnswer = try await api.fetchAgentMemoryStats()
            guard revision == resetRevision else { return }
            guard case .loaded(let newStats) = statsAnswer else { return refuse(statsAnswer) }
            let settingsAnswer = try await api.fetchAgentMemorySettings()
            guard revision == resetRevision else { return }
            guard case .loaded(let response) = settingsAnswer else { return refuse(settingsAnswer) }
            stats = newStats
            // A save in flight has the newer settings.
            if !isSaving { settings = response.settings }
            status = .ready
        } catch {
            guard revision == resetRevision, stats == nil else { return }
            status = .failed(error.localizedDescription)
        }
    }

    private func refuse<T>(_ answer: AgentMemoryFetch<T>) {
        stats = nil
        settings = nil
        hits = []
        status = if case .locked = answer { .locked } else { .unsupportedServer }
    }

    /// Returns false when the server refused; `saveError` then says why.
    @discardableResult
    public func save(_ patch: AgentMemoryPatch) async -> Bool {
        let revision = resetRevision
        isSaving = true
        saveError = nil
        var saved = false
        do {
            let response = try await api.updateAgentMemorySettings(patch)
            guard revision == resetRevision else { return false }
            settings = response.settings
            saved = true
        } catch {
            guard revision == resetRevision else { return false }
            saveError = error.localizedDescription
        }
        isSaving = false
        if saved { await refresh() }
        return saved
    }

    /// Waits for the search in progress. Read by tests.
    func waitForSearch() async {
        await searchTask?.value
    }

    private func search() {
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        hasSearched = false
        searchError = nil
        guard !text.isEmpty else {
            searchTask = nil
            isSearching = false
            hits = []
            return
        }
        isSearching = true
        searchTask = Task { [weak self, searchDebounce] in
            try? await Task.sleep(for: searchDebounce)
            guard !Task.isCancelled else { return }
            await self?.performSearch(text, generation: generation)
        }
    }

    private func performSearch(_ text: String, generation: UInt64) async {
        do {
            let answer = try await api.searchAgentMemory(query: String(text.prefix(200)))
            guard generation == searchGeneration else { return }
            isSearching = false
            guard case .loaded(let response) = answer else { return refuse(answer) }
            hits = response.hits
            hasSearched = true
        } catch {
            guard generation == searchGeneration else { return }
            isSearching = false
            hits = []
            searchError = error.localizedDescription
        }
    }

    /// Forgets everything. Called when private access or the pairing ends.
    public func reset() {
        query = ""
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        stats = nil
        settings = nil
        hits = []
        isSaving = false
        isSearching = false
        hasSearched = false
        saveError = nil
        searchError = nil
        status = .loading
        resetRevision &+= 1
    }
}
