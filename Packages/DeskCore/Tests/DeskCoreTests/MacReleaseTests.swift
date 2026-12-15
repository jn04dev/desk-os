import CryptoKit
import Foundation
import Testing
@testable import DeskCore

@Suite("MacRelease & Updater API")
struct MacReleaseTests {
    private func sampleRelease(
        version: String = "1.0.2",
        build: Int = 5,
        bundleId: String = "dev.jn04.desk.mac",
        minOsVersion: String = "15.0",
        sha256: String = String(repeating: "a", count: 64),
        sizeBytes: Int64 = 9_876_543,
        downloadPath: String = "/api/releases/mac/download"
    ) -> MacReleaseInfo {
        MacReleaseInfo(
            version: version,
            build: build,
            bundleId: bundleId,
            minOsVersion: minOsVersion,
            arch: ["arm64", "x86_64"],
            filename: "Desk-macOS-universal.zip",
            sha256: sha256,
            sizeBytes: sizeBytes,
            publishedAt: "2026-11-28T18:10:00Z",
            notes: "Feed scroll anchor, grouped activity rows, and private in-app updates.",
            downloadPath: downloadPath
        )
    }

    @Test("Decodes available and unavailable MacReleaseResponse payloads matching desk-v2 contract")
    func decodesServerContract() throws {
        let availableJSON = """
        {
          "available": true,
          "release": {
            "version": "1.0.2",
            "build": 5,
            "bundleId": "dev.jn04.desk.mac",
            "minOsVersion": "15.0",
            "arch": ["arm64", "x86_64"],
            "filename": "Desk-macOS-universal.zip",
            "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            "sizeBytes": 9876543,
            "publishedAt": "2026-11-28T18:10:00Z",
            "notes": "In-app updater + Feed scroll fix",
            "downloadPath": "/api/releases/mac/download"
          }
        }
        """
        let decoded = try JSONDecoder().decode(MacReleaseResponse.self, from: Data(availableJSON.utf8))
        #expect(decoded.available)
        let release = try #require(decoded.release)
        #expect(release.version == "1.0.2")
        #expect(release.build == 5)
        #expect(release.bundleId == "dev.jn04.desk.mac")
        #expect(release.arch == ["arm64", "x86_64"])
        #expect(release.sizeBytes == 9_876_543)
        #expect(release.displayVersion == "1.0.2 (5)")
        #expect(release.normalizedSHA256 == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")

        let unavailableJSON = #"{"available":false,"release":null}"#
        let empty = try JSONDecoder().decode(MacReleaseResponse.self, from: Data(unavailableJSON.utf8))
        #expect(!empty.available)
        #expect(empty.release == nil)
    }

    @Test("Compares semantic versions numerically and falls back to build number")
    func versionAndBuildComparison() {
        #expect(sampleRelease(version: "1.0.3", build: 1).isNewer(thanVersion: "1.0.2", build: 99))
        #expect(sampleRelease(version: "1.10.0", build: 1).isNewer(thanVersion: "1.2.0", build: 10))
        #expect(sampleRelease(version: "2.0", build: 1).isNewer(thanVersion: "1.9.9", build: 50))
        #expect(sampleRelease(version: "1.0.2", build: 5).isNewer(thanVersion: "1.0.2", build: 4))

        // Equal or older must return false
        #expect(!sampleRelease(version: "1.0.2", build: 5).isNewer(thanVersion: "1.0.2", build: 5))
        #expect(!sampleRelease(version: "1.0.2", build: 4).isNewer(thanVersion: "1.0.2", build: 5))
        #expect(!sampleRelease(version: "1.0.1", build: 99).isNewer(thanVersion: "1.0.2", build: 1))
        #expect(!sampleRelease(version: "1.0.0", build: 4).isNewer(thanVersion: "1.0", build: 4))
        #expect(sampleRelease(version: "1.0.0", build: 5).isNewer(thanVersion: "1.0", build: 4))
    }

    @Test("Fails closed on wrong bundleId, malformed version strings, or invalid build numbers")
    func rejectsMalformedOrMismatchedRelease() {
        #expect(!sampleRelease(bundleId: "com.evil.desk.mac").isNewer(thanVersion: "1.0.0", build: 1))
        #expect(!sampleRelease(bundleId: "dev.jn04.desk.ios").isNewer(thanVersion: "1.0.0", build: 1))
        #expect(!sampleRelease(version: "").isNewer(thanVersion: "1.0.0", build: 1))
        #expect(!sampleRelease(version: "1.0.2-beta").isNewer(thanVersion: "1.0.0", build: 1))
        #expect(!sampleRelease(version: "1..2").isNewer(thanVersion: "1.0.0", build: 1))
        #expect(!sampleRelease(version: " 1.0.3 ").isNewer(thanVersion: "1.0.0", build: 1))
        #expect(!sampleRelease(version: "1.0.3").isNewer(thanVersion: "bad", build: 1))
        #expect(!sampleRelease(version: "1.0.3", build: 0).isNewer(thanVersion: "1.0.2", build: 1))
        #expect(!sampleRelease(version: "1.0.3", build: -1).isNewer(thanVersion: "1.0.2", build: 1))
    }

    @Test("Validates SHA-256 hex format, minOsVersion compatibility, and safe downloadPath")
    func validatesIntegrityMetadataAndDownloadPaths() {
        #expect(sampleRelease(sha256: String(repeating: "A", count: 64)).normalizedSHA256 == String(repeating: "a", count: 64))
        #expect(sampleRelease(sha256: "short").normalizedSHA256 == nil)
        #expect(sampleRelease(sha256: String(repeating: "g", count: 64)).normalizedSHA256 == nil)

        #expect(sampleRelease(minOsVersion: "15.0").isCompatibleWithOSVersion("15.0"))
        #expect(sampleRelease(minOsVersion: "15.0").isCompatibleWithOSVersion("15.3.1"))
        #expect(sampleRelease(minOsVersion: "15.0").isCompatibleWithOSVersion("26.0"))
        #expect(!sampleRelease(minOsVersion: "15.2").isCompatibleWithOSVersion("15.1"))
        #expect(!sampleRelease(minOsVersion: "invalid").isCompatibleWithOSVersion("15.2"))

        // Allowed download paths
        #expect(MacReleaseInfo.isValidDownloadPath("/api/releases/mac/download"))
        #expect(MacReleaseInfo.isValidDownloadPath("/api/releases/mac/Desk-macOS-universal.zip"))
        #expect(MacReleaseInfo.isValidDownloadPath("/api/releases/mac/v1/Desk_1.0.2.zip"))

        // Rejected download paths
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/releases/mac/"))
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/other/download"))
        #expect(!MacReleaseInfo.isValidDownloadPath("https://evil.example/api/releases/mac/download"))
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/releases/mac/../secrets"))
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/releases/mac/%2e%2e/secrets"))
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/releases/mac/download?redirect=evil"))
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/releases/mac/download#frag"))
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/releases/mac//download"))
        #expect(!MacReleaseInfo.isValidDownloadPath("/api/releases/mac/./download"))
    }

    @Test("fetchLatestMacRelease and downloadMacRelease reuse auth without local-unlock header and reject bad paths")
    func apiClientFetchAndDownloadEnforceAuthAndPathPolicy() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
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

        let transport = MockHTTPTransport()
        let zipPayload = Data([0x50, 0x4B, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04])
        transport.handler = { req in
            if req.url?.path == "/api/releases/mac/latest" {
                let body = """
                {
                  "available": true,
                  "release": {
                    "version": "1.0.2",
                    "build": 5,
                    "bundleId": "dev.jn04.desk.mac",
                    "minOsVersion": "15.0",
                    "arch": ["arm64", "x86_64"],
                    "filename": "Desk-macOS-universal.zip",
                    "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                    "sizeBytes": 8,
                    "publishedAt": "2026-11-28T18:10:00Z",
                    "notes": "Test",
                    "downloadPath": "/api/releases/mac/download"
                  }
                }
                """
                return (Data(body.utf8), 200)
            }
            if req.url?.path == "/api/releases/mac/download" {
                return (zipPayload, 200)
            }
            return (Data(#"{"error":"not found"}"#.utf8), 404)
        }

        let api = DeskAPIClient(auth: auth, transport: transport)

        // 1) Fetch latest release metadata
        let res = try await api.fetchLatestMacRelease()
        #expect(res.available)
        let release = try #require(res.release)
        #expect(release.build == 5)

        let metaReq = try #require(transport.recordedRequests.first)
        #expect(metaReq.httpMethod == "GET")
        #expect(metaReq.url?.path == "/api/releases/mac/latest")
        #expect(metaReq.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-secret-token-1234567890")
        #expect(metaReq.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)
        #expect(!metaReq.httpShouldHandleCookies)

        // 2) Reject invalid download path BEFORE making any network call
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("desk-release-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let badDest = tempDir.appendingPathComponent("bad.zip")
        await #expect(throws: DeskAPIError.forbidden("Invalid Mac release download path.")) {
            try await api.downloadMacRelease(to: badDest, expectedPath: "/api/other/download", progress: nil)
        }
        await #expect(throws: DeskAPIError.forbidden("Invalid Mac release download path.")) {
            try await api.downloadMacRelease(to: badDest, expectedPath: "/api/releases/mac/../secrets", progress: nil)
        }
        #expect(transport.recordedRequests.count == 1)
        #expect(!FileManager.default.fileExists(atPath: badDest.path))

        // 3) Valid download writes bytes to disk and reports progress
        let goodDest = tempDir.appendingPathComponent("update.zip")
        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            var values: [Double] = []
            func append(_ v: Double) { lock.withLock { values.append(v) } }
        }
        let box = ProgressBox()
        try await api.downloadMacRelease(to: goodDest, expectedPath: try #require(release.downloadPath)) { frac in
            box.append(frac)
        }
        #expect(try Data(contentsOf: goodDest) == zipPayload)
        #expect(box.values.last == 1.0)

        let dlReq = try #require(transport.recordedRequests.last)
        #expect(dlReq.url?.path == "/api/releases/mac/download")
        #expect(dlReq.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-secret-token-1234567890")
        #expect(dlReq.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)

        // 4) Non-200 HTTP error surfaces DeskAPIError and leaves no file behind
        let errDest = tempDir.appendingPathComponent("err.zip")
        await #expect(throws: DeskAPIError.httpError(status: 404, message: "not found")) {
            try await api.downloadMacRelease(to: errDest, expectedPath: "/api/releases/mac/missing.zip", progress: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: errDest.path))
    }

    @Test("Loopback HTTP mode attaches Origin and omits Bearer on Mac release requests")
    func loopbackModeHeadersForReleaseEndpoints() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "http://127.0.0.1:8765/")!,
            bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(#"{"available":false,"release":null}"#.utf8), 200) }

        let api = DeskAPIClient(auth: auth, transport: transport)
        let res = try await api.fetchLatestMacRelease()
        #expect(!res.available)
        let req = try #require(transport.recordedRequests.first)
        #expect(req.url?.absoluteString == "http://127.0.0.1:8765/api/releases/mac/latest")
        #expect(req.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:8765")
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("Cleans stale desk-update-* staging dirs older than 1h while preserving fresh dirs, unrelated dirs, and symlinks")
    func cleansStaleStagingDirectoriesFailClosed() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("desk-cleaner-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date()
        let staleDate = now.addingTimeInterval(-7200) // 2 hours ago
        let freshDate = now.addingTimeInterval(-600)  // 10 minutes ago

        let staleDir = root.appendingPathComponent("desk-update-STALE-1", isDirectory: true)
        let freshDir = root.appendingPathComponent("desk-update-FRESH-1", isDirectory: true)
        let unrelatedDir = root.appendingPathComponent("other-temp-dir", isDirectory: true)
        let victimDir = root.appendingPathComponent("victim-target", isDirectory: true)
        let symlinkEntry = root.appendingPathComponent("desk-update-SYMLINK-1", isDirectory: false)
        let regularFile = root.appendingPathComponent("desk-update-FILE-1", isDirectory: false)

        try fm.createDirectory(at: staleDir, withIntermediateDirectories: false)
        try Data("leftover".utf8).write(to: staleDir.appendingPathComponent("update.zip"))
        try fm.createDirectory(at: freshDir, withIntermediateDirectories: false)
        try fm.createDirectory(at: unrelatedDir, withIntermediateDirectories: false)
        try fm.createDirectory(at: victimDir, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: symlinkEntry, withDestinationURL: victimDir)
        try Data("not-a-dir".utf8).write(to: regularFile)

        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: staleDir.path)
        try fm.setAttributes([.modificationDate: freshDate], ofItemAtPath: freshDir.path)
        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: unrelatedDir.path)
        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: victimDir.path)
        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: regularFile.path)

        let removed = MacUpdateStagingCleaner.cleanupStaleDirectories(
            in: root,
            olderThan: 3600,
            now: now,
            fileManager: fm
        )

        #expect(removed == 1)
        #expect(!fm.fileExists(atPath: staleDir.path))
        #expect(fm.fileExists(atPath: freshDir.path))
        #expect(fm.fileExists(atPath: unrelatedDir.path))
        #expect(fm.fileExists(atPath: victimDir.path))
        #expect(fm.fileExists(atPath: regularFile.path))
        // Symlink itself must not have been deleted or followed.
        let linkTarget = try fm.destinationOfSymbolicLink(atPath: symlinkEntry.path)
        #expect(linkTarget == victimDir.path)
    }

    @Test("Ed25519 manifest verification passes on valid signed release and matches canonical payload format")
    func ed25519ManifestVerificationPassesOnValidRelease() throws {
        let key = Curve25519.Signing.PrivateKey()
        let keyId = MacReleaseManifestVerifier.keyId(forPublicKeyRaw: key.publicKey.rawRepresentation)
        let trusted = [keyId: key.publicKey.rawRepresentation.base64EncodedString()]

        let signed = try MacReleaseManifestVerifier.sign(
            release: sampleRelease(version: "1.2.0", build: 25),
            privateKey: key,
            signedAt: "2026-12-03T18:00:00Z"
        )
        #expect(signed.keyId == keyId)
        #expect(signed.signedAt == "2026-12-03T18:00:00Z")
        #expect(signed.signature != nil)

        try MacReleaseManifestVerifier.verify(release: signed, trustedPublicKeysById: trusted)

        let canonical = try MacReleaseManifestVerifier.canonicalPayload(for: signed)
        let canonicalText = try #require(String(data: canonical, encoding: .utf8))
        let expected = """
        desk-mac-release-v1
        bundleId=dev.jn04.desk.mac
        version=1.2.0
        build=25
        minOsVersion=15.0
        arch=arm64,x86_64
        filename=Desk-macOS-universal.zip
        downloadPath=/api/releases/mac/download
        sha256=\(String(repeating: "a", count: 64))
        sizeBytes=9876543
        keyId=\(keyId)
        signedAt=2026-12-03T18:00:00Z
        """
        #expect(canonicalText == expected)

        let responseData = try JSONEncoder().encode(MacReleaseResponse(available: true, release: signed))
        let verified = try MacReleaseManifestVerifier.decodeAndVerifyResponse(
            from: responseData,
            trustedPublicKeysById: trusted
        )
        #expect(verified.available)
        #expect(verified.release == signed)
    }

    @Test("Ed25519 manifest verification fails closed on tampered sha256, version, size, missing signature, wrong key, and malformed JSON")
    func ed25519ManifestVerificationRejectsTamperingAndBadInputs() throws {
        let key = Curve25519.Signing.PrivateKey()
        let otherKey = Curve25519.Signing.PrivateKey()
        let keyId = MacReleaseManifestVerifier.keyId(forPublicKeyRaw: key.publicKey.rawRepresentation)
        let trusted = [keyId: key.publicKey.rawRepresentation.base64EncodedString()]

        let signed = try MacReleaseManifestVerifier.sign(
            release: sampleRelease(version: "1.2.0", build: 25),
            privateKey: key,
            signedAt: "2026-12-03T18:00:00Z"
        )

        // 1) Tampered sha256
        let tamperedSHA = MacReleaseInfo(
            version: signed.version,
            build: signed.build,
            bundleId: signed.bundleId,
            minOsVersion: signed.minOsVersion,
            arch: signed.arch,
            filename: signed.filename,
            sha256: String(repeating: "b", count: 64),
            sizeBytes: signed.sizeBytes,
            publishedAt: signed.publishedAt,
            notes: signed.notes,
            downloadPath: signed.downloadPath,
            signature: signed.signature,
            keyId: signed.keyId,
            signedAt: signed.signedAt
        )
        #expect(throws: MacReleaseVerificationError.invalidSignature) {
            try MacReleaseManifestVerifier.verify(release: tamperedSHA, trustedPublicKeysById: trusted)
        }

        // 2) Tampered version
        let tamperedVersion = MacReleaseInfo(
            version: "1.2.1",
            build: signed.build,
            bundleId: signed.bundleId,
            minOsVersion: signed.minOsVersion,
            arch: signed.arch,
            filename: signed.filename,
            sha256: signed.sha256,
            sizeBytes: signed.sizeBytes,
            publishedAt: signed.publishedAt,
            notes: signed.notes,
            downloadPath: signed.downloadPath,
            signature: signed.signature,
            keyId: signed.keyId,
            signedAt: signed.signedAt
        )
        #expect(throws: MacReleaseVerificationError.invalidSignature) {
            try MacReleaseManifestVerifier.verify(release: tamperedVersion, trustedPublicKeysById: trusted)
        }

        // 3) Tampered sizeBytes
        let tamperedSize = MacReleaseInfo(
            version: signed.version,
            build: signed.build,
            bundleId: signed.bundleId,
            minOsVersion: signed.minOsVersion,
            arch: signed.arch,
            filename: signed.filename,
            sha256: signed.sha256,
            sizeBytes: signed.sizeBytes + 1,
            publishedAt: signed.publishedAt,
            notes: signed.notes,
            downloadPath: signed.downloadPath,
            signature: signed.signature,
            keyId: signed.keyId,
            signedAt: signed.signedAt
        )
        #expect(throws: MacReleaseVerificationError.invalidSignature) {
            try MacReleaseManifestVerifier.verify(release: tamperedSize, trustedPublicKeysById: trusted)
        }

        // 4) Missing signature / keyId / signedAt
        let unsigned = sampleRelease(version: "1.2.0", build: 25)
        #expect(throws: MacReleaseVerificationError.missingSignature) {
            try MacReleaseManifestVerifier.verify(release: unsigned, trustedPublicKeysById: trusted)
        }

        // 5) Wrong key mapped to same keyId
        let wrongKeyMap = [keyId: otherKey.publicKey.rawRepresentation.base64EncodedString()]
        #expect(throws: MacReleaseVerificationError.invalidSignature) {
            try MacReleaseManifestVerifier.verify(release: signed, trustedPublicKeysById: wrongKeyMap)
        }

        // 6) Unknown keyId
        let otherKeyId = MacReleaseManifestVerifier.keyId(forPublicKeyRaw: otherKey.publicKey.rawRepresentation)
        let unknownKeyMap = [otherKeyId: otherKey.publicKey.rawRepresentation.base64EncodedString()]
        #expect(throws: MacReleaseVerificationError.untrustedKey(keyId)) {
            try MacReleaseManifestVerifier.verify(release: signed, trustedPublicKeysById: unknownKeyMap)
        }

        // 7) Malformed signature
        let badSig = MacReleaseInfo(
            version: signed.version,
            build: signed.build,
            bundleId: signed.bundleId,
            minOsVersion: signed.minOsVersion,
            arch: signed.arch,
            filename: signed.filename,
            sha256: signed.sha256,
            sizeBytes: signed.sizeBytes,
            publishedAt: signed.publishedAt,
            notes: signed.notes,
            downloadPath: signed.downloadPath,
            signature: "not-valid-base64!!!",
            keyId: signed.keyId,
            signedAt: signed.signedAt
        )
        #expect(throws: MacReleaseVerificationError.malformedSignature) {
            try MacReleaseManifestVerifier.verify(release: badSig, trustedPublicKeysById: trusted)
        }

        // 8) Malformed JSON
        do {
            _ = try MacReleaseManifestVerifier.decodeAndVerifyResponse(
                from: Data("{broken json".utf8),
                trustedPublicKeysById: trusted
            )
            Issue.record("Expected malformedJSON error")
        } catch let err as MacReleaseVerificationError {
            if case .malformedJSON = err {
                // Expected
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }
    }
}
