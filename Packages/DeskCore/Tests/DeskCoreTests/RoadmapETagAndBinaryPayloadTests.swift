import Foundation
import Testing
@testable import DeskCore

private final class HeaderAwareMockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _recordedRequests: [URLRequest] = []
    var handler: (@Sendable (URLRequest) throws -> (Data, Int, [String: String]))?

    var recordedRequests: [URLRequest] {
        lock.withLock { _recordedRequests }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let currentHandler: (@Sendable (URLRequest) throws -> (Data, Int, [String: String]))? = lock.withLock {
            _recordedRequests.append(request)
            return handler
        }
        let (body, status, headers) = try currentHandler?(request) ?? (Data("{}".utf8), 200, ["Content-Type": "application/json"])
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (body, response)
    }
}

@Suite("PR 7: Linear Roadmap ETag/304 & Binary Payloads")
struct RoadmapETagAndBinaryPayloadTests {
    private static func makeSampleRoadmapJSON(updatedAt: Int, title: String) -> String {
        """
        {
          "version": 1,
          "available": true,
          "updatedAt": \(updatedAt),
          "error": null,
          "viewer": { "id": "u-1", "name": "Alice Dev" },
          "defaultTeamKey": "DESK",
          "teams": [{ "id": "t-desk", "key": "DESK", "name": "Personal", "isPersonal": true }],
          "projects": [
            {
              "id": "p-1",
              "name": "\(title)",
              "description": "ETag caching verification project",
              "url": "https://linear.app/example/project/p-1",
              "state": "started",
              "progress": 0.5,
              "color": "#2563eb",
              "startDate": "2026-12-01",
              "targetDate": "2026-12-31",
              "teamIds": ["t-desk"],
              "teamKeys": ["DESK"],
              "leadId": "u-1",
              "leadName": "Alice Dev",
              "isMine": true,
              "milestones": [],
              "issues": [
                {
                  "id": "i-1",
                  "identifier": "DESK-1",
                  "title": "Verify ETag 304 caching",
                  "url": "https://linear.app/example/issue/DESK-1",
                  "teamKey": "DESK",
                  "stateName": "Todo",
                  "stateType": "unstarted",
                  "priority": 2,
                  "priorityLabel": "High",
                  "assigneeId": "u-1",
                  "assigneeName": "Alice Dev",
                  "isMine": true,
                  "milestoneId": null,
                  "parentId": null,
                  "createdAt": "2026-12-01T00:00:00Z",
                  "startedAt": null,
                  "completedAt": null,
                  "dueDate": "2026-12-20",
                  "cycleStartsAt": null,
                  "cycleEndsAt": null,
                  "blockedByIds": []
                }
              ]
            }
          ]
        }
        """
    }

    private func makePairedAuth() async throws -> DeskAuthManager {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        await auth.setLocalUnlockSession(
            token: "ephemeral-unlock-token-abcdef123456",
            expiresAtEpochMs: (Date().timeIntervalSince1970 + 600) * 1000
        )
        return auth
    }

    @Test("DeskStore caches linearRoadmapETag, preserves roadmap on 304 Not Modified, updates on 200, and clears on unpair")
    @MainActor
    func roadmapETag304Lifecycle() async throws {
        let suiteName = "desk.test.pr7.roadmap.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        final class RoadmapServerState: @unchecked Sendable {
            private let lock = NSLock()
            var etag = #""aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa""#
            var json = RoadmapETagAndBinaryPayloadTests.makeSampleRoadmapJSON(
                updatedAt: 1_796_000_000_000,
                title: "Initial Roadmap"
            )

            func setVersion(etag: String, updatedAt: Int, title: String) {
                lock.withLock {
                    self.etag = etag
                    self.json = RoadmapETagAndBinaryPayloadTests.makeSampleRoadmapJSON(
                        updatedAt: updatedAt,
                        title: title
                    )
                }
            }

            func handle(_ req: URLRequest) -> (Data, Int, [String: String]) {
                let (curETag, curJSON) = lock.withLock { (etag, json) }
                if req.httpMethod == "GET" && req.url?.path == "/api/linear/roadmap" {
                    if let inm = req.value(forHTTPHeaderField: "If-None-Match"),
                       inm == curETag || inm == "W/\(curETag)"
                    {
                        return (
                            Data(),
                            304,
                            ["ETag": curETag, "Cache-Control": "private, no-cache"]
                        )
                    }
                    return (
                        Data(curJSON.utf8),
                        200,
                        [
                            "Content-Type": "application/json",
                            "ETag": curETag,
                            "Cache-Control": "private, no-cache",
                        ]
                    )
                }
                if req.httpMethod == "POST" && req.url?.path == "/api/linear/refresh" {
                    return (
                        Data(curJSON.utf8),
                        200,
                        [
                            "Content-Type": "application/json",
                            "ETag": curETag,
                            "Cache-Control": "no-store",
                        ]
                    )
                }
                if req.url?.path == "/api/snapshot" {
                    let empty = (try? JSONEncoder().encode(DeskSnapshot.empty)) ?? Data("{}".utf8)
                    return (empty, 200, ["Content-Type": "application/json"])
                }
                return (Data(#"{"ok":true}"#.utf8), 200, ["Content-Type": "application/json"])
            }
        }

        let auth = try await makePairedAuth()
        let transport = HeaderAwareMockTransport()
        let backend = RoadmapServerState()
        transport.handler = { req in backend.handle(req) }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )
        await store.bootstrap()

        // 1. Initial GET -> 200 OK sets linearRoadmap + linearRoadmapETag
        await store.loadLinearRoadmap()
        #expect(store.linearRoadmap?.projects.first?.name == "Initial Roadmap")
        #expect(store.linearRoadmapETag == #""aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa""#)
        #expect(store.roadmapError == nil)

        // 2. Forced re-fetch sends If-None-Match and handles 304 Not Modified with zero JSON re-decode
        await store.loadLinearRoadmap(force: true)
        let secondGet = try #require(transport.recordedRequests.last(where: { $0.url?.path == "/api/linear/roadmap" }))
        #expect(secondGet.value(forHTTPHeaderField: "If-None-Match") == #""aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa""#)
        #expect(secondGet.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)
        #expect(store.linearRoadmap?.projects.first?.name == "Initial Roadmap")
        #expect(store.linearRoadmapETag == #""aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa""#)
        #expect(store.roadmapError == nil)

        // 3. Server updates roadmap with weak ETag -> forced re-fetch receives 200 and updates both snapshot & ETag
        backend.setVersion(
            etag: #"W/"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb""#,
            updatedAt: 1_796_000_060_000,
            title: "Updated Roadmap"
        )
        await store.loadLinearRoadmap(force: true)
        #expect(store.linearRoadmap?.projects.first?.name == "Updated Roadmap")
        #expect(store.linearRoadmapETag == #"W/"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb""#)
        #expect(store.roadmapError == nil)

        // 4. Refresh via POST /api/linear/refresh also updates linearRoadmapETag
        backend.setVersion(
            etag: #""cccccccccccccccccccccccccccccccc""#,
            updatedAt: 1_796_000_120_000,
            title: "Refreshed Roadmap"
        )
        await store.refreshLinearRoadmap()
        #expect(store.linearRoadmap?.projects.first?.name == "Refreshed Roadmap")
        #expect(store.linearRoadmapETag == #""cccccccccccccccccccccccccccccccc""#)

        // 5. Unpair clears both cached roadmap and cached ETag
        await store.unpair()
        #expect(store.linearRoadmap == nil)
        #expect(store.linearRoadmapETag == nil)
    }

    @Test("Binary voice enrollment sends raw application/octet-stream PCM16 (25%+ smaller) and falls back to legacy JSON on 415/400")
    func binaryVoiceEnrollmentAndLegacyFallback() async throws {
        let auth = try await makePairedAuth()
        let pcm16 = Data((0..<(16_000 * 2 * 3)).map { UInt8($0 & 0xff) }) // 96,000 raw bytes (3s @ 16kHz mono)
        let enrollOKJSON = """
        {
          "ok": true,
          "condition": "iphone",
          "clipCount": 1,
          "voicedSeconds": 2.9,
          "state": {
            "available": true,
            "modelReady": true,
            "mode": "off",
            "allowOwnerInterrupt": false,
            "threshold": 0.55,
            "conditions": [{"condition": "iphone", "clipCount": 1, "updatedAt": "2026-12-11T00:00:00Z"}],
            "lastScore": null
          }
        }
        """

        // 1. Modern server accepts binary PCM16 directly -> 1 request, >= 25% fewer uplink bytes vs base64 JSON
        let modernTransport = HeaderAwareMockTransport()
        modernTransport.handler = { req in
            #expect(req.url?.path == "/api/voice/enroll")
            #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
            #expect(req.value(forHTTPHeaderField: DeskProtocolConstants.conditionHeader) == "iphone")
            #expect(req.value(forHTTPHeaderField: DeskProtocolConstants.sampleRateHeader) == "16000")
            #expect(req.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == DeskProtocolConstants.binaryPayloadsCapability)
            #expect(req.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)
            return (Data(enrollOKJSON.utf8), 200, ["Content-Type": "application/json"])
        }
        let modernAPI = DeskAPIClient(auth: auth, transport: modernTransport)
        let modernResp = try await modernAPI.enrollSpeakerClip(condition: .iphone, pcm16: pcm16, sampleRate: 16_000)
        #expect(modernResp.ok == true)
        #expect(modernResp.clipCount == 1)
        #expect(modernTransport.recordedRequests.count == 1)

        let binaryWireBytes = try #require(modernTransport.recordedRequests.first?.httpBody?.count)
        let legacyJSONBytes = try JSONEncoder().encode(
            SpeakerEnrollRequest(condition: .iphone, sampleRate: 16_000, pcm16Base64: pcm16.base64EncodedString())
        ).count
        let uplinkSavings = 1.0 - (Double(binaryWireBytes) / Double(legacyJSONBytes))
        #expect(binaryWireBytes == pcm16.count)
        #expect(uplinkSavings >= 0.25)

        // 2. Older server returning HTTP 415 -> automatic fallback to legacy JSON pcm16Base64
        let transport415 = HeaderAwareMockTransport()
        transport415.handler = { req in
            if req.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream" {
                return (Data(#"{"ok":false,"error":"Unsupported Media Type"}"#.utf8), 415, ["Content-Type": "application/json"])
            }
            return (Data(enrollOKJSON.utf8), 200, ["Content-Type": "application/json"])
        }
        let api415 = DeskAPIClient(auth: auth, transport: transport415)
        let resp415 = try await api415.enrollSpeakerClip(condition: .iphone, pcm16: pcm16, sampleRate: 16_000)
        #expect(resp415.ok == true)
        #expect(transport415.recordedRequests.count == 2)
        #expect(transport415.recordedRequests[0].value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
        #expect(transport415.recordedRequests[1].value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(transport415.recordedRequests[1].value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)
        let fallbackBody = try #require(transport415.recordedRequests[1].httpBody)
        let fallbackJSON = try #require(try JSONSerialization.jsonObject(with: fallbackBody) as? [String: Any])
        #expect(fallbackJSON["condition"] as? String == "iphone")
        #expect(fallbackJSON["sampleRate"] as? Int == 16_000)
        #expect(fallbackJSON["pcm16Base64"] as? String == pcm16.base64EncodedString())

        // 3. Desk Server 1.4.3 returning HTTP 400 "Invalid JSON payload" -> automatic fallback to legacy JSON
        let transport400Legacy = HeaderAwareMockTransport()
        transport400Legacy.handler = { req in
            if req.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream" {
                return (Data(#"{"ok":false,"error":"Invalid JSON payload"}"#.utf8), 400, ["Content-Type": "application/json"])
            }
            return (Data(enrollOKJSON.utf8), 200, ["Content-Type": "application/json"])
        }
        let api400Legacy = DeskAPIClient(auth: auth, transport: transport400Legacy)
        let resp400Legacy = try await api400Legacy.enrollSpeakerClip(condition: .iphone, pcm16: pcm16, sampleRate: 16_000)
        #expect(resp400Legacy.ok == true)
        #expect(transport400Legacy.recordedRequests.count == 2)

        // 4. Real audio validation 400 (silence) MUST NOT double-send via legacy JSON fallback
        let transportSilence = HeaderAwareMockTransport()
        transportSilence.handler = { _ in
            return (
                Data(#"{"ok":false,"error":"Need at least 2.0s of voiced speech (detected 0.00s)."}"#.utf8),
                400,
                ["Content-Type": "application/json"]
            )
        }
        let apiSilence = DeskAPIClient(auth: auth, transport: transportSilence)
        await #expect(throws: DeskAPIError.self) {
            _ = try await apiSilence.enrollSpeakerClip(condition: .iphone, pcm16: pcm16, sampleRate: 16_000)
        }
        #expect(transportSilence.recordedRequests.count == 1)
    }

    @Test("readArtifact negotiates raw/binary payloads, supports ETag/304, and stays compatible with legacy JSON servers")
    func artifactBinaryNegotiationAndETag304() async throws {
        let auth = try await makePairedAuth()
        let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: UInt8(0x42), count: 4096))
        let expectedDataUrl = "data:image/png;base64,\(samplePNG.base64EncodedString())"
        let imgETag = #""11111111111111111111111111111111""#

        let transport = HeaderAwareMockTransport()
        transport.handler = { req in
            if req.url?.path == "/api/artifacts/art-img" {
                if req.value(forHTTPHeaderField: "If-None-Match") == imgETag {
                    return (Data(), 304, ["ETag": imgETag, "Cache-Control": "private, no-cache"])
                }
                return (
                    samplePNG,
                    200,
                    [
                        "Content-Type": "image/png",
                        "ETag": imgETag,
                        DeskProtocolConstants.artifactIdHeader: "art-img",
                        DeskProtocolConstants.artifactKindHeader: "image",
                        DeskProtocolConstants.artifactTitleHeader: "Chart%20Preview.png",
                        DeskProtocolConstants.artifactLocalHeader: "false",
                        DeskProtocolConstants.payloadFormatHeader: "binary",
                    ]
                )
            }
            if req.url?.path == "/api/artifacts/art-html" {
                return (
                    Data("<h1>Raw HTML</h1>".utf8),
                    200,
                    [
                        "Content-Type": "text/plain; charset=utf-8",
                        "ETag": #""22222222222222222222222222222222""#,
                        DeskProtocolConstants.artifactIdHeader: "art-html",
                        DeskProtocolConstants.artifactKindHeader: "html",
                        DeskProtocolConstants.artifactTitleHeader: "Report.html",
                        DeskProtocolConstants.artifactLocalHeader: "false",
                        DeskProtocolConstants.payloadFormatHeader: "raw",
                    ]
                )
            }
            // Legacy 1.4.3 server returning JSON regardless of Accept / X-Desk-Capabilities
            let legacyJSON = ##"{"ok":true,"id":"art-legacy","kind":"markdown","title":"Legacy.md","local":false,"content":"# Legacy"}"##
            return (Data(legacyJSON.utf8), 200, ["Content-Type": "application/json"])
        }

        let api = DeskAPIClient(auth: auth, transport: transport)

        // 1. Binary image fetch reconstructs ArtifactContentResponse and captures ETag
        let imgResult = try await api.readArtifact(id: "art-img", ifNoneMatch: nil)
        guard case .updated(let imgArt, let gotETag) = imgResult else {
            Issue.record("Expected .updated for binary image artifact")
            return
        }
        #expect(gotETag == imgETag)
        #expect(imgArt.ok == true)
        #expect(imgArt.id == "art-img")
        #expect(imgArt.kind == .image)
        #expect(imgArt.title == "Chart Preview.png")
        #expect(imgArt.local == false)
        #expect(imgArt.dataUrl == expectedDataUrl)
        #expect(transport.recordedRequests.last?.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == DeskProtocolConstants.binaryPayloadsCapability)

        // 2. Conditional fetch with matching ETag -> .notModified
        let cachedResult = try await api.readArtifact(id: "art-img", ifNoneMatch: imgETag)
        #expect(cachedResult == .notModified(etag: imgETag))

        // 3. Raw text/plain HTML artifact preserves kind=.html and raw content
        let htmlArt = try await api.readArtifact(id: "art-html")
        #expect(htmlArt.kind == .html)
        #expect(htmlArt.title == "Report.html")
        #expect(htmlArt.content == "<h1>Raw HTML</h1>")

        // 4. Legacy JSON server response decodes transparently
        let legacyArt = try await api.readArtifact(id: "art-legacy")
        #expect(legacyArt.ok == true)
        #expect(legacyArt.kind == .markdown)
        #expect(legacyArt.content == "# Legacy")
    }
}
