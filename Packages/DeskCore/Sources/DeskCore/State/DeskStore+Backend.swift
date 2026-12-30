import Foundation

/// The Desk Server on this Mac and the session that uses it (JND-207).
extension DeskStore {
    /// Looks after the server while Desk is connected to this Mac, and does nothing for a session with another Mac.
    /// The session itself does not wait for this: a server that runs is reached without it.
    public func useBackend(_ backend: EmbeddedBackendManager) async {
        guard isPaired, isLocalLoopbackSession, let port = URL(string: serverURLString)?.port else { return }
        backend.onServerReady = { [weak self] in
            guard let self, isPaired, isLocalLoopbackSession, !isConnected else { return }
            Task { await self.refreshNow() }
        }
        // Also later, when a server that ran keeps stopping.
        backend.onProblem = { [weak self] problem in
            guard let self, isPaired, isLocalLoopbackSession else { return }
            showToast(problem.localizedDescription, isError: true)
        }
        await backend.ensureRunning(port: port)
    }

    /// The Mac woke up: live updates reconnect, the server is asked at once whether it is there, and what the
    /// screen shows is brought up to date, all without waiting for a retry.
    public func refreshAfterWake(backend: EmbeddedBackendManager?) async {
        guard isPaired else { return }
        await wakeLiveSync()
        if isLocalLoopbackSession { await backend?.macDidWake() }
        guard isPaired, let health = try? await api.health(), health.ok else { return }
        await refreshNow()
        await haveServerLookNow()
    }

    /// The app is in front again. After it was in the background, the server also looks at Herdr at once. After a
    /// moment without the focus, for example under Control Center, there is nothing new to look for.
    public func becameActive(afterBackground: Bool) async {
        guard isPaired else { return }
        await wakeLiveSync()
        if isSnapshotStreamConnected {
            // Tiny WS refresh probe tests suspended-socket liveness without a redundant HTTP GET.
            await snapshotStream.requestRefresh()
        } else {
            await refreshNow()
        }
        if afterBackground { await haveServerLookNow() }
    }

    /// Without this the server notices only after its own delays what changed while the Mac slept. What it finds comes
    /// over the live connection. A server from before this request knows no such path, and everything goes on as before.
    private func haveServerLookNow() async {
        guard isPaired, (try? await api.refreshSystem()) != nil else { return }
        await refreshIfWebSocketDisconnected()
    }
}
