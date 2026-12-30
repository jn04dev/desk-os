import Foundation
import Observation

/// What the File Map destination can show right now.
public enum MasterFileIndexStatus: Sendable, Equatable {
    /// Nothing asked for yet, or the first answer is on its way.
    case loading
    case ready
    /// This Desk Server has no Master File Index.
    case unsupportedServer
    /// Private local access is locked on this device.
    case locked
    case failed(String)

    /// Title and explanation shown instead of the list, nil while there is a list or a first load.
    public var notice: (title: String, detail: String)? {
        switch self {
        case .loading, .ready:
            return nil
        case .unsupportedServer:
            return ("File Map needs a newer Desk Server", "Update Desk Server to enable Master File Index")
        case .locked:
            return ("File Map is locked", "Unlock local access on your Mac to browse indexed files")
        case .failed(let message):
            return ("File Map could not be loaded", "\(message)\nCheck that Desk Server is running, then try again.")
        }
    }
}

/// State of the Files destination, one per `DeskStore`. Its own observable object, so typing in the search
/// field or a new index never re-runs a view that only reads the Desk snapshot.
///
/// Every filter change shows a result at once from the files already here, then asks the server, which also
/// searches the files that were not loaded.
@MainActor
@Observable
public final class MasterFileIndexStore {
    public nonisolated static let pageSize = 500
    /// The server's own upper limit.
    public nonisolated static let maxLimit = 10_000

    public private(set) var status: MasterFileIndexStatus = .loading
    public private(set) var sections: [MasterFileSection] = []
    public private(set) var projects: [MasterFileProject] = []
    public private(set) var visibleCount = 0
    /// Files that match on the server. Equal to `visibleCount` until the server has answered this filter.
    public private(set) var totalCount = 0
    public private(set) var devDriveMounted = false
    /// The server could not index everything, so a file can be missing here.
    public private(set) var isIncomplete = false
    public private(set) var isLoading = false
    /// The last fetch failed while older files stay on screen.
    public private(set) var refreshError: String?
    /// Changes whenever everything here was dropped (lock, unpair, new pairing), so a visible view loads again.
    public private(set) var resetRevision: UInt64 = 0
    /// Pin targets being saved: paths and project names.
    public private(set) var savingPinTargets: Set<String> = []

    public var searchText = "" {
        didSet { if searchText != oldValue { filterChanged(delay: searchDebounce) } }
    }
    public private(set) var selectedProject: String?
    public private(set) var kindFilter: MasterFileKindFilter = .all

    public var hasMore: Bool { totalCount > visibleCount && limit < Self.maxLimit }
    public var filter: MasterFileFilter {
        MasterFileFilter(search: searchText, project: selectedProject, kind: kindFilter)
    }

    private struct Answer {
        let filter: MasterFileFilter
        let response: MasterFileIndexResponse
    }

    /// The same files as a map (JND-188). It gets every answer and forgets everything together with this store.
    public let map: FileMapStore

    @ObservationIgnored private let api: DeskAPIClient
    @ObservationIgnored private let searchDebounce: Duration
    /// The last answer without any filter, and the last answer of all.
    @ObservationIgnored private var unfiltered: MasterFileIndexResponse?
    @ObservationIgnored private var latest: Answer?
    @ObservationIgnored private var limit = MasterFileIndexStore.pageSize
    /// The limit of the last answer. A failed Load more goes back to it, so trying again skips nothing.
    @ObservationIgnored private var answeredLimit = MasterFileIndexStore.pageSize
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var fetchGeneration: UInt64 = 0
    /// A rescan the user asked for that no answer has covered yet: a search typed meanwhile must not lose it.
    @ObservationIgnored private var owesRescan = false
    /// The whole index was asked for, because a file moved on the map was not on the first page. It is asked
    /// once: false again only when that request failed.
    @ObservationIgnored private var hasFetchedForMap = false

    /// `defaults` keeps the map's arrangement on this device; nil keeps it in memory.
    public init(api: DeskAPIClient, searchDebounce: Duration = .milliseconds(150), defaults: UserDefaults? = nil) {
        self.api = api
        map = FileMapStore(defaults: defaults)
        self.searchDebounce = searchDebounce
    }

    // MARK: - Filters

    public func selectKind(_ kind: MasterFileKindFilter) {
        guard kind != kindFilter else { return }
        kindFilter = kind
        if map.filter.kind != kind { map.setFilter(FileMapFilter.allCases.first { $0.kind == kind } ?? .all) }
        filterChanged(delay: nil)
    }

    /// The filter row of the map. Kinds are asked of the server too, the others only look at the files here.
    public func selectMapFilter(_ filter: FileMapFilter) {
        map.setFilter(filter)
        selectKind(filter.kind)
    }

    /// Narrows the list to one project; choosing it again shows all of them.
    public func toggleProject(_ name: String) {
        selectedProject = selectedProject == name ? nil : name
        filterChanged(delay: nil)
    }

    public func clearFilters() {
        map.setFilter(.all)
        guard !filter.isEmpty || !searchText.isEmpty else { return }
        selectedProject = nil
        kindFilter = .all
        searchText = ""
        filterChanged(delay: nil)
    }

    private func filterChanged(delay: Duration?) {
        rebuild()
        fetch(after: delay)
    }

    // MARK: - Loading

    /// Loads the index, keeping what is on screen until the answer is here. `rescan` makes the server look at
    /// the disk again instead of answering from its last scan.
    @discardableResult
    public func load(rescan: Bool = false) -> Task<Void, Never> {
        if rescan { owesRescan = true }
        // Trying again after an error shows that it is loading, not the old error.
        if case .failed = status { status = .loading }
        return fetch(after: nil)
    }

    @discardableResult
    public func loadMore() -> Task<Void, Never>? {
        guard hasMore, !isLoading else { return nil }
        limit = min(limit + Self.pageSize, Self.maxLimit)
        return fetch(after: nil)
    }

    /// Waits for the fetch in progress. Read by tests.
    func waitForFetch() async {
        await fetchTask?.value
    }

    @discardableResult
    private func fetch(after delay: Duration?) -> Task<Void, Never> {
        fetchTask?.cancel()
        fetchGeneration &+= 1
        let generation = fetchGeneration
        isLoading = true
        let task = Task { [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.performFetch(generation: generation)
        }
        fetchTask = task
        return task
    }

    private func performFetch(generation: UInt64) async {
        guard generation == fetchGeneration else { return }
        let filter = self.filter
        let rescan = owesRescan
        let requestedLimit = limit
        do {
            let result = try await api.fetchMasterFileIndex(filter: filter, limit: requestedLimit, refresh: rescan)
            guard generation == fetchGeneration else { return }
            isLoading = false
            refreshError = nil
            answeredLimit = requestedLimit
            if rescan { owesRescan = false }
            switch result {
            case .loaded(let response):
                if filter.isEmpty { unfiltered = response }
                latest = Answer(filter: filter, response: response)
                status = .ready
                rebuild()
                fetchForMap()
            case .unsupportedServer:
                dropFiles()
                status = .unsupportedServer
            case .locked:
                dropFiles()
                status = .locked
            }
        } catch {
            guard generation == fetchGeneration else { return }
            isLoading = false
            // The whole index did not arrive, so moved files may still be missing: the next answer asks again.
            if requestedLimit == Self.maxLimit, answeredLimit < Self.maxLimit { hasFetchedForMap = false }
            limit = answeredLimit
            if latest == nil {
                status = .failed(error.localizedDescription)
            } else {
                refreshError = error.localizedDescription
            }
        }
    }

    /// A file the user moved must not drop off the map because it got too old for the first page. Asked once:
    /// a moved file that no longer exists stays missing.
    private func fetchForMap() {
        guard !hasFetchedForMap, filter.isEmpty, hasMore, map.missingFileCount > 0 else { return }
        hasFetchedForMap = true
        limit = Self.maxLimit
        fetch(after: nil)
    }

    /// Forgets everything here and the map arrangement saved on this device. For unpairing.
    func erase() {
        reset()
        map.erase()
    }

    /// Forgets everything, filters included. Called when private access or the pairing ends.
    public func reset() {
        fetchTask?.cancel()
        fetchTask = nil
        dropFiles()
        limit = Self.pageSize
        answeredLimit = Self.pageSize
        owesRescan = false
        hasFetchedForMap = false
        selectedProject = nil
        kindFilter = .all
        searchText = ""
        // Last: clearing the search text starts a fetch, which must not outlive the reset.
        fetchTask?.cancel()
        fetchTask = nil
        fetchGeneration &+= 1
        isLoading = false
        refreshError = nil
        savingPinTargets = []
        status = .loading
        resetRevision &+= 1
    }

    private func dropFiles() {
        unfiltered = nil
        latest = nil
        rebuild()
        map.scrub()
    }

    // MARK: - Pins

    /// Pins the file, or takes its own pin away. A pin on its project stays. Returns what went wrong, if anything.
    public func toggleFilePin(_ item: MasterFileItem) async -> String? {
        await togglePin(.file, target: item.path, label: item.name)
    }

    public func toggleProjectPin(_ project: MasterFileProject) async -> String? {
        await togglePin(.project, target: project.name, label: project.name)
    }

    private func togglePin(_ type: MasterFilePinTarget, target: String, label: String) async -> String? {
        guard let pins = latest?.response.pins, !savingPinTargets.contains(target) else { return nil }
        let revision = resetRevision
        savingPinTargets.insert(target)
        defer { if revision == resetRevision { savingPinTargets.remove(target) } }

        let existing = pins.first {
            $0.targetType == type && (type == .file ? $0.target == target : $0.target.lowercased() == target.lowercased())
        }
        var failure: String?
        do {
            let answer = if let existing {
                try await api.removeMasterFilePin(id: existing.id)
            } else {
                try await api.addMasterFilePin(MasterFilePinRequest(targetType: type, target: target, label: label))
            }
            guard revision == resetRevision else { return nil }
            if let pins = answer.pins {
                unfiltered = unfiltered?.applying(pins: pins)
                latest = latest.map { Answer(filter: $0.filter, response: $0.response.applying(pins: pins)) }
                rebuild()
            }
        } catch {
            guard revision == resetRevision else { return nil }
            failure = error.localizedDescription
        }
        // Also after a failure: the pins may have changed on another device.
        fetch(after: nil)
        return failure
    }

    // MARK: - What the views show

    private func rebuild() {
        let filter = self.filter
        // The last answer can hold files the first page does not.
        var seen: Set<String> = []
        let here = ((latest?.response.items ?? []) + (unfiltered?.items ?? [])).filter { seen.insert($0.path).inserted }
        let items: [MasterFileItem]
        if let latest, latest.filter == filter {
            items = latest.response.items
            totalCount = max(latest.response.totalCount, items.count)
        } else {
            // Not answered yet: search what is here.
            items = MasterFileIndexFormatter.filter(here, by: filter, roots: latest?.response.rootsScanned ?? [])
            totalCount = items.count
        }
        visibleCount = items.count
        let response = latest?.response
        sections = MasterFileIndexFormatter.sections(items: items, nowMs: response?.generatedAt ?? 0)
        projects = MasterFileIndexFormatter.orderedProjects(response?.projects ?? [])
        devDriveMounted = response?.devDriveMounted ?? false
        isIncomplete = response.map { $0.omittedCount > 0 || !$0.partialRoots.isEmpty } ?? false
        // Without files (locked, or none yet) the map gets nothing: it would show the projects made on it, and
        // what is searched for.
        guard let response else { return }
        map.apply(MasterFileMapSource(
            items: here,
            projects: projects,
            pins: response.pins,
            roots: response.rootsScanned,
            filter: filter,
            matches: Set(items.map(\.path))
        ))
    }
}
