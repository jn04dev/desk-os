import Foundation

/// Spaces with a plain shell and no agent (JND-218).
extension DeskStore {
    /// Opens a new plain terminal and shows it.
    /// - Parameters:
    ///   - label: Nil for the next free name.
    ///   - cwd: Nil for the home folder.
    @discardableResult
    public func createTerminal(label: String? = nil, cwd: String? = nil) async -> Bool {
        guard isPaired, !isCreatingTerminal else { return false }
        isCreatingTerminal = true
        defer { isCreatingTerminal = false }
        let generation = pairingGeneration

        // An older server does not know `mode`: it would start an agent and say that all went well.
        switch await shellGate.load() {
        case .supported: break
        case .serverTooOld:
            showToast(PlainTerminalCopy.serverTooOld, isError: true)
            return false
        case .unreachable(let message):
            if generation == pairingGeneration { showToast(message, isError: true) }
            return false
        }

        let name = Self.trimmed(label) ?? Self.nextTerminalLabel(taken: snapshot.spaces.map(\.label))
        do {
            let created = try await api.createSpace(SpaceCreateRequest(shellLabel: name, cwd: Self.trimmed(cwd)))
            guard generation == pairingGeneration else { return false }
            guard created.ok, let spaceKey = created.spaceKey else {
                showToast(created.error ?? "Could not create Space.", isError: true)
                return false
            }
            await refreshIfWebSocketDisconnected()
            showNewSpace(key: spaceKey, tab: .terminal)
            return true
        } catch {
            guard generation == pairingGeneration else { return false }
            let problem = RemoteShellCopy.problem(error, needsPairing: RemoteShellCopy.openNeedsPairing)
            showToast(problem ?? error.localizedDescription, isError: true)
            return false
        }
    }

    /// What this Space is best shown with: nobody writes to the feed of a plain shell.
    public func preferredTab(for space: Space) -> SpaceTab {
        space.primaryPane?.isPlainShell == true ? .terminal : .feed
    }

    static func nextTerminalLabel(taken: [String]) -> String {
        let taken = Set(taken.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() })
        let base = PlainTerminalCopy.spaceLabel
        guard taken.contains(base) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) }!
    }

    private static func trimmed(_ text: String?) -> String? {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}
