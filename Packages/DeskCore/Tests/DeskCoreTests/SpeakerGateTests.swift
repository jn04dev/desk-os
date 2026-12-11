import Foundation
import Testing
@testable import DeskCore

@Suite("Speaker Gate Models, API & Store")
@MainActor
struct SpeakerGateTests {
    private func makePairedAuth(localUnlockSecret: String? = "unlock-secret-1234567890") async throws -> DeskAuthManager {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: localUnlockSecret,
            device: nil
        )
        return auth
    }

    @Test("Decodes exact speaker-gate payload and handles unknown mode/conditions leniently")
    func decodesSpeakerGatePayloadAndUnknownValues() throws {
        let json = """
        {
          "available": true,
          "modelReady": true,
          "mode": "shadow",
          "allowOwnerInterrupt": true,
          "threshold": 0.62,
          "conditions": [
            {"condition": "iphone", "clipCount": 2, "updatedAt": "2026-12-08T03:00:00Z"},
            {"condition": "future_headset", "clipCount": 1, "updatedAt": "2026-12-08T03:05:00Z"}
          ],
          "lastScore": {
            "score": 0.742,
            "matchedCondition": "iphone",
            "verdict": "owner",
            "at": "2026-12-08T03:10:00Z"
          }
        }
        """
        let state = try JSONDecoder().decode(SpeakerGateState.self, from: Data(json.utf8))
        #expect(state.available)
        #expect(state.modelReady)
        #expect(state.mode == .shadow)
        #expect(state.allowOwnerInterrupt)
        #expect(state.threshold == 0.62)
        #expect(!state.isUnsupportedServer)
        #expect(state.hasEnrolledVoiceprint)
        #expect(state.totalClipCount == 3)
        #expect(state.clipCount(for: .iphone) == 2)
        #expect(state.clipCount(for: .airpods) == 0)
        #expect(state.conditions.last?.displayLabel == "Future Headset")
        #expect(state.lastScore?.formattedScore == "0.74")
        #expect(state.lastScore?.matchedConditionLabel == "iPhone")
        #expect(state.canSelectMode(.fast))
        #expect(state.canSelectMode(.strict))

        // Unknown mode falls back cleanly to .off; threshold clamps to [0.20, 0.90]
        let unknownJson = """
        {
          "available": true,
          "modelReady": true,
          "mode": "hyper_strict_v9",
          "allowOwnerInterrupt": false,
          "threshold": 1.75,
          "conditions": [],
          "lastScore": null
        }
        """
        let unknownState = try JSONDecoder().decode(SpeakerGateState.self, from: Data(unknownJson.utf8))
        #expect(unknownState.mode == .off)
        #expect(unknownState.threshold == 0.90)
        #expect(!unknownState.hasEnrolledVoiceprint)
        #expect(unknownState.canSelectMode(.off))
        #expect(unknownState.canSelectMode(.shadow))
        #expect(!unknownState.canSelectMode(.fast))
        #expect(!unknownState.canSelectMode(.strict))
    }

    @Test("404 / 405 / HTML from older Desk Server maps cleanly to unsupportedServer with zero toast or error")
    func olderServerReturnsUnsupportedCleanly() async throws {
        let auth = try await makePairedAuth()
        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/voice/speaker-gate" {
                return (Data(#"{"error":"Not Found"}"#.utf8), 404)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "SpeakerGate404-\(UUID().uuidString)")!
        )
        await store.bootstrap()
        await store.loadSpeakerGate(force: true)

        #expect(store.speakerGate?.isUnsupportedServer == true)
        #expect(store.speakerGateError == nil)
        #expect(store.toast == nil)

        // HTML fallback (e.g. SPA catch-all) also maps cleanly to unsupportedServer
        transport.handler = { req in
            if req.url?.path == "/api/voice/speaker-gate" {
                return (Data("<!doctype html><html><body>Desk</body></html>".utf8), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }
        await store.loadSpeakerGate(force: true)
        #expect(store.speakerGate?.isUnsupportedServer == true)
        #expect(store.speakerGateError == nil)
        await store.snapshotStream.stop()
    }

    @Test("Speaker gate endpoints never attach X-Desk-Local-Unlock and enforce enrollment before Fast/Strict")
    func speakerGatePrivacyBoundaryAndEnrollmentLifecycle() async throws {
        final class MockSpeakerGateBackend: @unchecked Sendable {
            private let lock = NSLock()
            var clipCount = 0
            var currentMode = "off"
            var allowInterrupt = false
            var threshold = 0.55

            func stateJSON() -> String {
                lock.withLock {
                    let conds = clipCount > 0
                        ? #"[{"condition":"iphone","clipCount":\#(clipCount),"updatedAt":"2026-12-08T03:45:00Z"}]"#
                        : "[]"
                    return """
                    {"available":true,"modelReady":true,"mode":"\(currentMode)","allowOwnerInterrupt":\(allowInterrupt),"threshold":\(threshold),"conditions":\(conds),"lastScore":null}
                    """
                }
            }

            func applyUpdate(_ obj: [String: Any]) -> String {
                lock.withLock {
                    if let m = obj["mode"] as? String { currentMode = m }
                    if let a = obj["allowOwnerInterrupt"] as? Bool { allowInterrupt = a }
                    if let t = obj["threshold"] as? Double { threshold = t }
                }
                return stateJSON()
            }

            func enroll() -> String {
                let count: Int = lock.withLock {
                    clipCount += 1
                    return clipCount
                }
                return """
                {"ok":true,"condition":"iphone","clipCount":\(count),"voicedSeconds":11.4,"state":\(stateJSON())}
                """
            }

            func clear() -> String {
                lock.withLock {
                    clipCount = 0
                    currentMode = "off"
                }
                return stateJSON()
            }
        }

        let auth = try await makePairedAuth()
        await auth.setLocalUnlockSession(token: "live-local-unlock-secret-token", expiresAtEpochMs: (Date().timeIntervalSince1970 + 600) * 1000)

        let transport = MockHTTPTransport()
        let backend = MockSpeakerGateBackend()

        transport.handler = { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            if path == "/api/voice/speaker-gate" && method == "GET" {
                return (Data(backend.stateJSON().utf8), 200)
            }
            if path == "/api/voice/speaker-gate" && method == "POST" {
                if let body = req.httpBody,
                   let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                {
                    return (Data(backend.applyUpdate(obj).utf8), 200)
                }
                return (Data(backend.stateJSON().utf8), 200)
            }
            if path == "/api/voice/enroll" && method == "POST" {
                return (Data(backend.enroll().utf8), 200)
            }
            if (path == "/api/voice/enroll/iphone" || path == "/api/voice/enroll") && method == "DELETE" {
                return (Data(backend.clear().utf8), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "SpeakerGateLifecycle-\(UUID().uuidString)")!
        )
        await store.bootstrap()
        await store.loadSpeakerGate(force: true)

        #expect(store.speakerGate?.mode == .off)
        #expect(store.speakerGate?.hasEnrolledVoiceprint == false)

        // 1. Client blocks Fast/Strict when 0 clips enrolled without hitting server
        let blockedFast = await store.updateSpeakerGate(mode: .fast)
        #expect(!blockedFast)
        #expect(store.speakerGateError != nil)
        #expect(!transport.recordedRequests.contains(where: { $0.httpMethod == "POST" && $0.url?.path == "/api/voice/speaker-gate" }))

        // 2. Shadow mode works even with 0 clips enrolled
        let shadowOK = await store.updateSpeakerGate(mode: .shadow)
        #expect(shadowOK)
        #expect(store.speakerGate?.mode == .shadow)

        // 3. Enroll a 4-second PCM16 clip for iPhone
        let pcm16 = Data(repeating: 0x22, count: SpeakerEnrollmentPolicy.bytesPerSecond * 4)
        let enrollResp = await store.enrollSpeakerClip(condition: .iphone, pcm16: pcm16)
        #expect(enrollResp?.ok == true)
        #expect(enrollResp?.clipCount == 1)
        #expect(store.speakerGate?.clipCount(for: .iphone) == 1)
        #expect(store.speakerGate?.hasEnrolledVoiceprint == true)

        let enrollReq = try #require(transport.recordedRequests.last(where: { $0.url?.path == "/api/voice/enroll" && $0.httpMethod == "POST" }))
        let enrollBody = try #require(enrollReq.httpBody)
        #expect(enrollReq.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
        #expect(enrollReq.value(forHTTPHeaderField: DeskProtocolConstants.conditionHeader) == "iphone")
        #expect(enrollReq.value(forHTTPHeaderField: DeskProtocolConstants.sampleRateHeader) == "16000")
        #expect(enrollReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == DeskProtocolConstants.binaryPayloadsCapability)
        #expect(enrollBody == pcm16)

        // 4. Now Strict + allowOwnerInterrupt + threshold succeed
        let strictOK = await store.updateSpeakerGate(mode: .strict, allowOwnerInterrupt: true, threshold: 0.64)
        #expect(strictOK)
        #expect(store.speakerGate?.mode == .strict)
        #expect(store.speakerGate?.allowOwnerInterrupt == true)
        #expect(store.speakerGate?.threshold == 0.64)

        // 5. Delete specific condition resets count and server returns off mode
        let clearOne = await store.clearSpeakerEnrollment(condition: .iphone)
        #expect(clearOne)
        #expect(store.speakerGate?.hasEnrolledVoiceprint == false)
        #expect(store.speakerGate?.mode == .off)

        // 6. Verify ZERO /api/voice/* requests ever attached X-Desk-Local-Unlock
        let voiceRequests = transport.recordedRequests.filter { ($0.url?.path ?? "").hasPrefix("/api/voice") }
        #expect(!voiceRequests.isEmpty)
        for req in voiceRequests {
            #expect(req.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)
        }

        // 7. Unpair wipes speaker gate state cleanly
        await store.unpair()
        #expect(store.speakerGate == nil)
        #expect(store.speakerGateError == nil)
    }

    @Test("API rejects empty, odd-byte, or >30s PCM16 enrollment payloads before hitting network")
    func enrollRejectsMalformedOrOversizedClips() async throws {
        let auth = try await makePairedAuth()
        let transport = MockHTTPTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)

        await #expect(throws: DeskAPIError.self) {
            _ = try await api.enrollSpeakerClip(condition: .macClose, pcm16: Data())
        }
        await #expect(throws: DeskAPIError.self) {
            _ = try await api.enrollSpeakerClip(condition: .macClose, pcm16: Data([0x01, 0x02, 0x03]))
        }
        await #expect(throws: DeskAPIError.self) {
            _ = try await api.enrollSpeakerClip(
                condition: .macClose,
                pcm16: Data(count: SpeakerEnrollmentPolicy.serverMaxPCMBytes + 2)
            )
        }
        #expect(transport.recordedRequests.isEmpty)
    }

    @Test("SpeakerEnrollmentBuffer enforces Int16 alignment, 3s min, 25s cap, and wipes bytes on take/clear")
    func enrollmentBufferAlignmentCapAndWipe() {
        var buffer = SpeakerEnrollmentBuffer(maxBytes: SpeakerEnrollmentPolicy.bytesPerSecond * 4)
        #expect(buffer.byteCount == 0)
        #expect(!buffer.isMinimumMet)
        #expect(!buffer.isAtCap)

        // Odd byte count truncates down to even Int16 boundary
        buffer.append(pcm16: Data(repeating: 0x11, count: 101))
        #expect(buffer.byteCount == 100)

        // Fill past 3s minimum
        buffer.append(pcm16: Data(repeating: 0x22, count: SpeakerEnrollmentPolicy.bytesPerSecond * 3))
        #expect(buffer.isMinimumMet)
        #expect(!buffer.isAtCap)

        // Appending more caps strictly at maxBytes (4s)
        let capped = buffer.append(pcm16: Data(repeating: 0x33, count: SpeakerEnrollmentPolicy.bytesPerSecond * 5))
        #expect(capped)
        #expect(buffer.isAtCap)
        #expect(buffer.byteCount == SpeakerEnrollmentPolicy.bytesPerSecond * 4)
        #expect(buffer.durationSeconds == 4.0)

        let taken = buffer.takeAndWipe()
        #expect(taken.count == SpeakerEnrollmentPolicy.bytesPerSecond * 4)
        #expect(buffer.byteCount == 0)
        #expect(buffer.durationSeconds == 0)
    }
}
