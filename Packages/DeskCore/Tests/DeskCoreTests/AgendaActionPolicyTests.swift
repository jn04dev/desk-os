import Foundation
import Testing
@testable import DeskCore

/// OS-2 and OS-3: the agenda keeps the server's failure reason, and offers Allow and Deny only on approvals.
@Suite("Agenda action policy")
@MainActor
struct AgendaActionPolicyTests {
    private static let fallback = "Could not allow that request."

    private func prompt(_ kind: PermissionPromptKind) -> PermissionPrompt {
        PermissionPrompt(
            id: "perm-1", spaceKey: "beta", spaceLabel: "BETA", paneId: "w1:p1", agent: .claude,
            promptText: "Which database?", kind: kind, detectedAt: 0, local: false
        )
    }

    private func makeStore(respondBody: String) async throws -> DeskStore {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(respondBody.utf8), 200) }
        return DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "desk.tests.agenda-policy.\(UUID().uuidString)")!
        )
    }

    // MARK: - OS-2

    @Test("The server's reason stays on screen when an agenda action fails")
    func serverReasonIsKept() async throws {
        let store = try await makeStore(
            respondBody: #"{"delivered":false,"paneId":"w1:p1","error":"Keystroke rejected by pane"}"#
        )
        // An older error on screen must not count as this action's reason, nor be left standing for it.
        store.showToast("Older error", isError: true)
        let ok = await store.reportingFailure(fallback: Self.fallback) {
            await store.respondToPermission(prompt(.approval), responseText: "allow_once")
        }
        #expect(!ok)
        #expect(store.toast?.message == "Keystroke rejected by pane")
        #expect(store.toast?.isError == true)
    }

    @Test("The generic text shows when a failed action gave no reason, even over an older error")
    func fallbackShowsForSilentFailure() async throws {
        let store = try await makeStore(respondBody: "{}")
        store.showToast("Older error", isError: true)
        #expect(await store.reportingFailure(fallback: Self.fallback) { false } == false)
        #expect(store.toast?.message == Self.fallback)
        #expect(store.toast?.isError == true)
    }

    @Test("A non-error message is not a failure reason, and success shows no fallback")
    func successAndInfoToasts() async throws {
        let store = try await makeStore(respondBody: "{}")
        #expect(await store.reportingFailure(fallback: Self.fallback) { true })
        #expect(store.toast == nil)
        await store.reportingFailure(fallback: Self.fallback) {
            store.showToast("Working on it")
            return false
        }
        #expect(store.toast?.message == Self.fallback)
    }

    @Test("Agenda views report failures through the store, never by overwriting the toast")
    func viewsUseReportingFailure() throws {
        for path in ["DeskMacApp/Views/MacAgendaRail.swift", "DeskApp/Views/AgendaSheetView.swift"] {
            let source = try MacSourceGuard.strippedSource(path)
            #expect(source.contains("store.reportingFailure(fallback:"), "\(path)")
            #expect(!source.contains("store.showToast("), "\(path) overwrites the server's reason")
        }
    }

    // MARK: - OS-3

    @Test("Only an approval offers Allow and Deny")
    func onlyApprovalsOfferAllowDeny() {
        #expect(prompt(.approval).offersAllowDeny)
        #expect(!prompt(.input).offersAllowDeny)
        #expect(!prompt(.error).offersAllowDeny)
    }

    @Test("Both detail sheets give open questions a reply box and Open instead of Allow and Deny")
    func detailSheetsGateAllowDeny() throws {
        let sheets = [
            ("MacAgendaDetailSheet", "DeskMacApp/Views/MacAgendaRail.swift"),
            ("AgendaDetailSheet", "DeskApp/Views/AgendaSheetView.swift"),
        ]
        for (name, path) in sheets {
            let sheet = try MacSourceGuard.structSource(named: name, in: path)
            let gate = try #require(sheet.range(of: "where !prompt.offersAllowDeny:"), "\(name) has no gate")
            let rest = sheet[gate.upperBound...]
            let nextCase = try #require(rest.range(of: "case .permission"), "\(name) has no approval case")
            let question = rest[..<nextCase.lowerBound]
            #expect(question.contains(#"TextField("Reply""#), "\(name)")
            #expect(question.contains(#"Button("Open")"#), "\(name)")
            #expect(!question.contains("Allow\"") && !question.contains("Deny\""), "\(name)")
            #expect(rest[nextCase.lowerBound...].contains("Allow\""), "\(name) lost Allow for approvals")
        }
    }

    // MARK: - What gets approved is what is shown

    @Test("The Agenda shows a permission request only through the view that keeps it word for word")
    func permissionRequestsAreShownVerbatim() throws {
        let view = try MacSourceGuard.structSource(named: "PermissionRequestText", in: "DeskShared/PermissionRequestText.swift")
        #expect(view.contains("Text(verbatim: prompt.promptText)"))

        // The Mac rail also reads the raw words for its search and its tooltip, and its row preview counts
        // their lines and starts again when they change. Anything else would draw them.
        // Each file draws the request twice: the rows and details, or the row's shown and measured copies.
        let otherUses = [
            "DeskMacApp/Views/MacAgendaRail.swift": [#"return "\(value.spaceLabel) \(value.promptText)""#, ".help(prompt.promptText)"],
            "DeskMacApp/Views/MacPermissionPreview.swift": [
                ".id(prompt.promptText)", "PermissionPreviewBudget.exceeds(prompt.promptText, width: shown.width)",
            ],
            "DeskApp/Views/AgendaSheetView.swift": [],
        ]
        for (path, allowed) in otherUses {
            var source = try MacSourceGuard.strippedSource(path)
            let drawn = source.components(separatedBy: "PermissionRequestText(prompt: prompt)").count - 1
            let expected = path == "DeskMacApp/Views/MacAgendaRail.swift" ? 1 : 2
            #expect(drawn == expected, "\(path): draws the request \(drawn) times")
            for use in allowed {
                #expect(source.contains(use), "\(path)")
                source = source.replacingOccurrences(of: use, with: "")
            }
            #expect(!source.contains("promptText"), "\(path) draws a permission request some other way")
        }
    }

    @Test("A cut-off request's Review opens its details and answers nothing")
    func reviewOpensTheDetails() throws {
        let rail = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacAgendaRail.swift")
        #expect(rail.contains("MacPermissionPreview(prompt: prompt) { needsReview in"))
        #expect(rail.contains("onReview: { selectedRow = .permission(prompt) },"))
        // The rail has no Allow of its own, outside the answer buttons and the details.
        #expect(!rail.contains(#"railActionButton("Allow""#))
    }
}
