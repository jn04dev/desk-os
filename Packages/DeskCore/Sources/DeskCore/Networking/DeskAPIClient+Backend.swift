import Foundation

/// The routes about Herdr and the agents on the Mac that runs Desk Server (JND-216). All but `refreshSystem` answer
/// only on that Mac itself.
extension DeskAPIClient {
    /// Has the server look at Herdr and the agents at once instead of after its delays. It also starts a built-in
    /// Herdr again that the server had stopped starting.
    /// - Returns: Whether Herdr answers.
    @discardableResult
    public func refreshSystem() async throws -> Bool {
        struct Answer: Decodable { let herdrOnline: Bool }
        let (data, status) = try await answer(method: "POST", path: "/api/system/refresh")
        return try Self.decode(Answer.self, from: data, status: status).herdrOnline
    }

    public func backendSettings() async throws -> BackendSettings {
        let (data, status) = try await answer(method: "GET", path: "/api/settings/backend")
        return try Self.decode(SettingsAnswer.self, from: data, status: status).settings
    }

    public func setBackendSettings(_ settings: BackendSettings) async throws -> BackendSettingsOutcome {
        let body = try JSONEncoder().encode(settings)
        let (data, status) = try await answer(method: "PATCH", path: "/api/settings/backend", body: body)
        if status == 502, let saved = try? JSONDecoder().decode(SettingsAnswer.self, from: data) {
            return .savedForNextStart(saved.settings)
        }
        return .applied(try Self.decode(SettingsAnswer.self, from: data, status: status).settings)
    }

    public func agentHookPreview(_ agent: AgentCLI) async throws(AgentHookError) -> AgentHookPreview {
        try await hookAnswer(method: "GET", path: Self.hookPath(agent))
    }

    /// Changes the settings files of the agent. Only after the person saw `previewId` and agreed.
    public func installAgentHook(_ agent: AgentCLI, previewId: String) async throws(AgentHookError) -> AgentHookPreview {
        struct Consent: Encodable {
            let consent = true
            let previewId: String
        }
        let body = try? JSONEncoder().encode(Consent(previewId: previewId))
        return try await hookAnswer(method: "POST", path: Self.hookPath(agent) + "/install", body: body)
    }

    private struct SettingsAnswer: Decodable { let settings: BackendSettings }
    private struct Refusal: Decodable {
        let ok: Bool?
        let error: String?
    }

    private static func hookPath(_ agent: AgentCLI) -> String { "/api/system/agent-hooks/\(agent.rawValue)" }

    private func hookAnswer(method: String, path: String, body: Data? = nil) async throws(AgentHookError) -> AgentHookPreview {
        let data: Data, status: Int
        do {
            (data, status) = try await answer(method: method, path: path, body: body)
        } catch {
            throw .failed(error.localizedDescription)
        }
        if (200...299).contains(status) {
            guard let preview = try? JSONDecoder().decode(AgentHookPreview.self, from: data) else { throw .failed(nil) }
            return preview
        }
        let refusal = try? JSONDecoder().decode(Refusal.self, from: data)
        switch status {
        // A server that does not know the path answers 404 too, but without `ok`.
        case 404: throw refusal?.ok == false ? .agentMissing : .serverTooOld
        case 409: throw .changed
        default: throw .failed(refusal?.error)
        }
    }

    private static func decode<Answer: Decodable>(_ type: Answer.Type, from data: Data, status: Int) throws -> Answer {
        guard (200...299).contains(status) else {
            let reason = (try? JSONDecoder().decode(Refusal.self, from: data))?.error
            throw DeskAPIError.httpError(status: status, message: reason ?? "")
        }
        do {
            return try JSONDecoder().decode(Answer.self, from: data)
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }
}
