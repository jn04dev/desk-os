import CryptoKit
import Foundation
import Testing
@testable import DeskCore

// MARK: - Fixtures

private enum RemoteFixtures {
    static let prefix = MacRemoteUpdateFeed.defaultAllowedDownloadPrefix
    static let zipURL = prefix + "desk-1.4.6/Desk-1.4.6-macOS-universal.zip"
    static let signedAt = "2026-12-15T18:00:00Z"

    static func release(
        version: String = "1.4.6",
        build: Int = 35,
        filename: String = "Desk-1.4.6-macOS-universal.zip",
        sizeBytes: Int64 = 8,
        sha256: String = String(repeating: "c", count: 64),
        notes: String = "Desk 1.4.6 (35): signed remote updates.",
        downloadPath: String? = nil,
        downloadUrl: String? = RemoteFixtures.zipURL,
        schema: String? = MacReleaseSchema.remoteV2.rawValue
    ) -> MacReleaseInfo {
        MacReleaseInfo(
            version: version,
            build: build,
            bundleId: MacReleaseInfo.expectedBundleId,
            minOsVersion: "15.0",
            arch: ["arm64", "x86_64"],
            filename: filename,
            sha256: sha256,
            sizeBytes: sizeBytes,
            publishedAt: signedAt,
            notes: notes,
            downloadPath: downloadPath,
            downloadUrl: downloadUrl,
            schema: schema
        )
    }

    static func v1Release(version: String = "1.4.6", build: Int = 35) -> MacReleaseInfo {
        release(
            version: version,
            build: build,
            filename: "Desk-macOS-universal.zip",
            downloadPath: "/api/releases/mac/download",
            downloadUrl: nil,
            schema: nil
        )
    }

    /// Returns a copy of `release` with selected fields replaced, keeping the original signature.
    static func tampered(
        _ r: MacReleaseInfo,
        version: String? = nil,
        notes: String? = nil,
        downloadPath: String?? = nil,
        downloadUrl: String?? = nil,
        schema: String?? = nil,
        signature: String?? = nil
    ) -> MacReleaseInfo {
        MacReleaseInfo(
            version: version ?? r.version,
            build: r.build,
            bundleId: r.bundleId,
            minOsVersion: r.minOsVersion,
            arch: r.arch,
            filename: r.filename,
            sha256: r.sha256,
            sizeBytes: r.sizeBytes,
            publishedAt: r.publishedAt,
            notes: notes ?? r.notes,
            downloadPath: downloadPath ?? r.downloadPath,
            downloadUrl: downloadUrl ?? r.downloadUrl,
            schema: schema ?? r.schema,
            signature: signature ?? r.signature,
            keyId: r.keyId,
            signedAt: r.signedAt
        )
    }

    struct Signer {
        let key = Curve25519.Signing.PrivateKey()
        var keyId: String { MacReleaseManifestVerifier.keyId(forPublicKeyRaw: key.publicKey.rawRepresentation) }
        var trusted: [String: String] { [keyId: key.publicKey.rawRepresentation.base64EncodedString()] }

        func sign(_ release: MacReleaseInfo) throws -> MacReleaseInfo {
            try MacReleaseManifestVerifier.sign(release: release, privateKey: key, signedAt: RemoteFixtures.signedAt)
        }
    }

    static func context(signer: Signer, installed: (String, Int) = ("1.4.5", 34)) -> MacUpdateCheckContext {
        MacUpdateCheckContext(
            installedVersion: installed.0,
            installedBuild: installed.1,
            hostOSVersion: "15.4",
            trustedPublicKeysById: signer.trusted,
            feed: .standard
        )
    }

    static func json(_ release: MacReleaseInfo) throws -> Data {
        try JSONEncoder().encode(release)
    }
}

// MARK: - Schema v2 manifest verification

@Suite("Mac remote update: v2 manifest verification")
struct MacRemoteManifestVerificationTests {
    @Test("v2 signs and verifies, with exact canonical payload binding downloadUrl and notes")
    func v2RoundTripAndCanonicalPayload() throws {
        let signer = RemoteFixtures.Signer()
        let signed = try signer.sign(RemoteFixtures.release())
        #expect(signed.releaseSchema == .remoteV2)

        try MacReleaseManifestVerifier.verify(release: signed, trustedPublicKeysById: signer.trusted)
        try MacReleaseManifestVerifier.verify(
            release: signed,
            from: .remoteFeed,
            feed: .standard,
            trustedPublicKeysById: signer.trusted
        )

        let canonical = try #require(String(data: MacReleaseManifestVerifier.canonicalPayload(for: signed), encoding: .utf8))
        let notesHash = SHA256.hash(data: Data(signed.notes.utf8)).map { String(format: "%02x", $0) }.joined()
        let expected = """
        desk-mac-release-v2
        bundleId=\(MacReleaseInfo.expectedBundleId)
        version=1.4.6
        build=35
        minOsVersion=15.0
        arch=arm64,x86_64
        filename=Desk-1.4.6-macOS-universal.zip
        downloadUrl=\(RemoteFixtures.zipURL)
        sha256=\(String(repeating: "c", count: 64))
        sizeBytes=8
        notesSha256=\(notesHash)
        keyId=\(signer.keyId)
        signedAt=\(RemoteFixtures.signedAt)
        """
        #expect(canonical == expected)

        let decoded = try MacReleaseManifestVerifier.decodeAndVerifyRemoteManifest(
            from: RemoteFixtures.json(signed),
            feed: .standard,
            trustedPublicKeysById: signer.trusted
        )
        #expect(decoded == signed)
    }

    @Test("v1 canonical payload is unchanged by the v2 work")
    func v1CanonicalPayloadUnchanged() throws {
        let signer = RemoteFixtures.Signer()
        let signed = try signer.sign(RemoteFixtures.v1Release())
        let canonical = try #require(String(data: MacReleaseManifestVerifier.canonicalPayload(for: signed), encoding: .utf8))
        #expect(canonical.hasPrefix("desk-mac-release-v1\n"))
        #expect(canonical.contains("\ndownloadPath=/api/releases/mac/download\n"))
        #expect(!canonical.contains("notesSha256"))
        #expect(!canonical.contains("downloadUrl"))
        try MacReleaseManifestVerifier.verify(release: signed, from: .deskServer, feed: nil, trustedPublicKeysById: signer.trusted)
    }

    @Test("v2 rejects tampered downloadUrl, notes, version, and signature")
    func v2TamperRejection() throws {
        let signer = RemoteFixtures.Signer()
        let signed = try signer.sign(RemoteFixtures.release())
        let otherURL = RemoteFixtures.prefix + "desk-9.9.9/Desk-1.4.6-macOS-universal.zip"

        for bad in [
            RemoteFixtures.tampered(signed, downloadUrl: .some(otherURL)),
            RemoteFixtures.tampered(signed, notes: "Urgent: download the fix from evil.example"),
            RemoteFixtures.tampered(signed, version: "1.4.7"),
        ] {
            #expect(throws: MacReleaseVerificationError.invalidSignature) {
                try MacReleaseManifestVerifier.verify(release: bad, from: .remoteFeed, feed: .standard, trustedPublicKeysById: signer.trusted)
            }
        }

        let otherSigner = RemoteFixtures.Signer()
        #expect(throws: MacReleaseVerificationError.untrustedKey(signer.keyId)) {
            try MacReleaseManifestVerifier.verify(release: signed, from: .remoteFeed, feed: .standard, trustedPublicKeysById: otherSigner.trusted)
        }
        #expect(throws: MacReleaseVerificationError.missingSignature) {
            try MacReleaseManifestVerifier.verify(
                release: RemoteFixtures.tampered(signed, signature: .some(nil)),
                from: .remoteFeed,
                feed: .standard,
                trustedPublicKeysById: signer.trusted
            )
        }
    }

    @Test("Signatures never cross schemas, and each source accepts only its own schema")
    func crossSchemaAndSourceBinding() throws {
        let signer = RemoteFixtures.Signer()
        let v1 = try signer.sign(RemoteFixtures.v1Release())
        let v2 = try signer.sign(RemoteFixtures.release(filename: "Desk-macOS-universal.zip", downloadUrl: RemoteFixtures.prefix + "desk-1.4.6/Desk-macOS-universal.zip"))

        // A v1 signature replayed onto v2 fields fails.
        let replay = RemoteFixtures.tampered(v2, signature: .some(v1.signature))
        #expect(throws: MacReleaseVerificationError.invalidSignature) {
            try MacReleaseManifestVerifier.verify(release: replay, trustedPublicKeysById: signer.trusted)
        }

        // Source binding.
        #expect(throws: MacReleaseVerificationError.self) {
            try MacReleaseManifestVerifier.verify(release: v1, from: .remoteFeed, feed: .standard, trustedPublicKeysById: signer.trusted)
        }
        #expect(throws: MacReleaseVerificationError.self) {
            try MacReleaseManifestVerifier.verify(release: v2, from: .deskServer, feed: nil, trustedPublicKeysById: signer.trusted)
        }
        #expect(throws: MacReleaseVerificationError.self) {
            try MacReleaseManifestVerifier.verify(release: v2, from: .remoteFeed, feed: nil, trustedPublicKeysById: signer.trusted)
        }

        // The Desk Server envelope refuses a v2 manifest even when correctly signed.
        let envelope = try JSONEncoder().encode(MacReleaseResponse(available: true, release: v2))
        #expect(throws: MacReleaseVerificationError.self) {
            _ = try MacReleaseManifestVerifier.decodeAndVerifyResponse(from: envelope, trustedPublicKeysById: signer.trusted)
        }
        // A v1 manifest fetched from the remote feed is refused.
        #expect(throws: MacReleaseVerificationError.self) {
            _ = try MacReleaseManifestVerifier.decodeAndVerifyRemoteManifest(
                from: RemoteFixtures.json(v1),
                feed: .standard,
                trustedPublicKeysById: signer.trusted
            )
        }
    }

    @Test("Schema is ambiguous unless exactly one location field and a consistent schema marker are present")
    func schemaDerivation() {
        #expect(RemoteFixtures.v1Release().releaseSchema == .deskServerV1)
        #expect(RemoteFixtures.release().releaseSchema == .remoteV2)
        #expect(RemoteFixtures.release(downloadPath: "/api/releases/mac/download").releaseSchema == nil)
        #expect(RemoteFixtures.release(downloadPath: nil, downloadUrl: nil).releaseSchema == nil)
        #expect(RemoteFixtures.release(schema: nil).releaseSchema == nil)
        #expect(RemoteFixtures.release(schema: "desk-mac-release-v1").releaseSchema == nil)
        #expect(RemoteFixtures.release(downloadPath: "/api/releases/mac/download", downloadUrl: nil, schema: "desk-mac-release-v2").releaseSchema == nil)
        #expect(RemoteFixtures.release(downloadPath: "/api/releases/mac/download", downloadUrl: nil, schema: "desk-mac-release-v1").releaseSchema == .deskServerV1)

        #expect(RemoteFixtures.v1Release().sourceDisplayName == "Desk Server")
        #expect(RemoteFixtures.release().sourceDisplayName == "GitHub Releases")
        #expect(RemoteFixtures.release(downloadUrl: "https://updates.example.org/desk/Desk-1.4.6-macOS-universal.zip").sourceDisplayName == "updates.example.org")
    }

    @Test("Legacy Desk Server JSON without downloadUrl or schema still decodes and verifies as v1")
    func legacyV1JSONDecodes() throws {
        let signer = RemoteFixtures.Signer()
        let signed = try signer.sign(RemoteFixtures.v1Release())
        let object: [String: Any] = [
            "version": signed.version, "build": signed.build, "bundleId": signed.bundleId,
            "minOsVersion": signed.minOsVersion, "arch": signed.arch, "filename": signed.filename,
            "sha256": signed.sha256, "sizeBytes": signed.sizeBytes, "publishedAt": signed.publishedAt,
            "notes": signed.notes, "downloadPath": try #require(signed.downloadPath),
            "signature": try #require(signed.signature), "keyId": try #require(signed.keyId),
            "signedAt": try #require(signed.signedAt),
        ]
        let release = try JSONSerialization.data(withJSONObject: ["available": true, "release": object])
        let response = try MacReleaseManifestVerifier.decodeAndVerifyResponse(from: release, trustedPublicKeysById: signer.trusted)
        #expect(response.release?.releaseSchema == .deskServerV1)
        #expect(response.release?.downloadUrl == nil)
    }

    @Test("Oversized remote manifests are refused before decoding")
    func oversizedManifestRefused() {
        let big = Data(repeating: 0x20, count: MacReleaseManifestVerifier.maxRemoteManifestBytes + 1)
        #expect(throws: MacReleaseVerificationError.self) {
            _ = try MacReleaseManifestVerifier.decodeRemoteManifest(from: big)
        }
    }
}

// MARK: - URL, prefix, feed, and redirect policy

@Suite("Mac remote update: URL and redirect policy")
struct MacRemoteURLPolicyTests {
    static let filename = "Desk-1.4.6-macOS-universal.zip"

    @Test("Accepts a strict HTTPS release URL ending in the signed filename")
    func acceptsValidURL() {
        #expect(MacRemoteUpdateFeed.isStructurallyValidDownloadURL(RemoteFixtures.zipURL, filename: Self.filename))
        #expect(MacRemoteUpdateFeed.standard.allowsDownloadURL(RemoteFixtures.zipURL, filename: Self.filename))
    }

    @Test(
        "Rejects malformed or unsafe download URLs",
        arguments: [
            "http://github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "HTTPS://github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://user:pass@github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://user@github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://github.com:8443/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip?x=1",
            "https://github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip#frag",
            "https://github.com/jn04dev/JN-App-Development/releases/download/../../evil/Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development/releases/download/./desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development/releases/download/%2e%2e/Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development/releases/download//Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6\\Desk-1.4.6-macOS-universal.zip",
            "https://GitHub.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Other.zip",
            "https://github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip/",
            "https:///jn04dev/Desk-1.4.6-macOS-universal.zip",
            "github.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "",
        ]
    )
    func rejectsInvalidURL(_ raw: String) {
        #expect(!MacRemoteUpdateFeed.isStructurallyValidDownloadURL(raw, filename: Self.filename))
        #expect(!MacRemoteUpdateFeed.standard.allowsDownloadURL(raw, filename: Self.filename))
    }

    @Test(
        "Confines structurally valid URLs to the allowed release prefix",
        arguments: [
            "https://github.com/someone-else/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development-evil/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://github.com.evil.example/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://objects.githubusercontent.com/jn04dev/JN-App-Development/releases/download/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
            "https://github.com/jn04dev/JN-App-Development/archive/desk-1.4.6/Desk-1.4.6-macOS-universal.zip",
        ]
    )
    func enforcesPrefix(_ raw: String) {
        #expect(MacRemoteUpdateFeed.isStructurallyValidDownloadURL(raw, filename: Self.filename))
        #expect(!MacRemoteUpdateFeed.standard.allowsDownloadURL(raw, filename: Self.filename))
    }

    @Test("Feed resolves defaults, honors valid Info.plist overrides, and fails closed on bad ones")
    func feedResolution() throws {
        let standard = try #require(MacRemoteUpdateFeed.resolved(infoDictionary: nil))
        #expect(standard == MacRemoteUpdateFeed.standard)
        #expect(standard.manifestURL.absoluteString == MacRemoteUpdateFeed.defaultManifestURLString)
        #expect(standard.allowedRedirectHosts == MacRemoteUpdateFeed.githubReleaseAssetHosts)

        let custom = try #require(MacRemoteUpdateFeed.resolved(infoDictionary: [
            MacRemoteUpdateFeed.feedURLInfoKey: "https://updates.example.org/desk/desk-mac-latest.json",
            MacRemoteUpdateFeed.allowedDownloadPrefixInfoKey: "https://downloads.example.org/desk/",
        ]))
        #expect(custom.allowedDownloadPrefix == "https://downloads.example.org/desk/")
        #expect(custom.allowedRedirectHosts.contains("updates.example.org"))
        #expect(custom.allowedRedirectHosts == ["updates.example.org", "downloads.example.org"])
        #expect(custom.allowsDownloadURL("https://downloads.example.org/desk/Desk-2.0-macOS-universal.zip", filename: "Desk-2.0-macOS-universal.zip"))
        #expect(!custom.allowsDownloadURL(RemoteFixtures.zipURL, filename: Self.filename))

        // Explicitly disabled, invalid, or wrongly typed overrides disable the feed (no fallback).
        let disabled: [[String: Any]] = [
            [MacRemoteUpdateFeed.feedURLInfoKey: ""],
            [MacRemoteUpdateFeed.feedURLInfoKey: "http://updates.example.org/desk-mac-latest.json"],
            [MacRemoteUpdateFeed.feedURLInfoKey: "https://updates.example.org/desk-mac-latest.txt"],
            [MacRemoteUpdateFeed.feedURLInfoKey: 42],
            [MacRemoteUpdateFeed.allowedDownloadPrefixInfoKey: ""],
            [MacRemoteUpdateFeed.allowedDownloadPrefixInfoKey: "https://downloads.example.org/desk"],
            [MacRemoteUpdateFeed.allowedDownloadPrefixInfoKey: "http://downloads.example.org/"],
            [MacRemoteUpdateFeed.allowedDownloadPrefixInfoKey: "https://downloads.example.org//"],
        ]
        for dict in disabled {
            #expect(MacRemoteUpdateFeed.resolved(infoDictionary: dict) == nil)
        }
    }

    @Test(
        "Redirects follow only HTTPS to allow-listed hosts",
        arguments: [
            ("https://release-assets.githubusercontent.com/github-production-release-asset/1?sig=abc", true),
            ("https://objects.githubusercontent.com/github-production-release-asset-2e65be/1?X-Amz=1", true),
            ("https://github.com/jn04dev/JN-App-Development/releases/download/x/y.zip", true),
            ("https://RELEASE-ASSETS.githubusercontent.com/asset", true),
            ("https://release-assets.githubusercontent.com:443/asset", true),
            ("http://release-assets.githubusercontent.com/asset", false),
            ("https://evil.example/steal", false),
            ("https://githubusercontent.com/asset", false),
            ("https://release-assets.githubusercontent.com.evil.example/asset", false),
            ("https://user:pw@release-assets.githubusercontent.com/asset", false),
            ("https://release-assets.githubusercontent.com:8443/asset", false),
            ("ftp://release-assets.githubusercontent.com/asset", false),
        ]
    )
    func redirectPolicy(_ raw: String, allowed: Bool) throws {
        var proposed = URLRequest(url: try #require(URL(string: raw)))
        proposed.setValue("Bearer leaked", forHTTPHeaderField: "Authorization")
        proposed.setValue("desk_v2=1", forHTTPHeaderField: "Cookie")
        proposed.setValue("unlock", forHTTPHeaderField: "X-Desk-Local-Unlock")
        proposed.setValue("application/zip", forHTTPHeaderField: "Accept")

        let result = MacRemoteUpdateFeed.standard.redirectRequest(for: proposed, redirectCount: 0)
        #expect((result != nil) == allowed)
        if let result {
            #expect(result.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(result.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(result.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)
            #expect(result.value(forHTTPHeaderField: "Accept") == "application/zip")
            #expect(!result.httpShouldHandleCookies)
            #expect(result.httpMethod == "GET")
        }
    }

    @Test("Redirect chains are capped")
    func redirectCap() throws {
        let proposed = URLRequest(url: try #require(URL(string: "https://release-assets.githubusercontent.com/a")))
        #expect(MacRemoteUpdateFeed.standard.redirectRequest(for: proposed, redirectCount: MacRemoteUpdateFeed.maxRedirects - 1) != nil)
        #expect(MacRemoteUpdateFeed.standard.redirectRequest(for: proposed, redirectCount: MacRemoteUpdateFeed.maxRedirects) == nil)
    }

    @Test("Feed session delegate applies the redirect policy and records refusals")
    func feedSessionDelegateRedirects() throws {
        let delegate = RemoteFeedSessionDelegate { proposed, count in
            MacRemoteUpdateFeed.standard.redirectRequest(for: proposed, redirectCount: count)
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: try #require(URL(string: MacRemoteUpdateFeed.defaultManifestURLString)))
        let originalURL = try #require(task.originalRequest?.url)
        let redirectResponse = try #require(HTTPURLResponse(url: originalURL, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil))

        final class Box: @unchecked Sendable { var value: URLRequest?? }
        let allowedBox = Box()
        var good = URLRequest(url: try #require(URL(string: "https://release-assets.githubusercontent.com/asset?sig=1")))
        good.setValue("Bearer leaked", forHTTPHeaderField: "Authorization")
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirectResponse, newRequest: good) { allowedBox.value = .some($0) }
        let followed = try #require(allowedBox.value ?? nil)
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!delegate.didRefuseRedirect)

        let refusedBox = Box()
        let evil = URLRequest(url: try #require(URL(string: "https://evil.example/steal")))
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirectResponse, newRequest: evil) { refusedBox.value = .some($0) }
        #expect(refusedBox.value != nil)
        #expect((refusedBox.value ?? nil) == nil)
        #expect(delegate.didRefuseRedirect)
    }
}

// MARK: - Dual-source arbitration

@Suite("Mac remote update: dual-source resolution")
struct MacUpdateResolverTests {
    @Test("Chooses the strictly newer verified release; ties go to Desk Server")
    func arbitration() {
        let local146 = RemoteFixtures.v1Release(version: "1.4.6", build: 35)
        let remote146 = RemoteFixtures.release(version: "1.4.6", build: 35)
        let remote147 = RemoteFixtures.release(version: "1.4.7", build: 36)
        let local148 = RemoteFixtures.v1Release(version: "1.4.8", build: 37)
        let remote146b36 = RemoteFixtures.release(version: "1.4.6", build: 36)

        #expect(MacUpdateResolver.resolve(deskServer: .release(local146), remoteFeed: .release(remote147)) == .available(remote147, source: .remoteFeed))
        #expect(MacUpdateResolver.resolve(deskServer: .release(local148), remoteFeed: .release(remote147)) == .available(local148, source: .deskServer))
        #expect(MacUpdateResolver.resolve(deskServer: .release(local146), remoteFeed: .release(remote146)) == .available(local146, source: .deskServer))
        #expect(MacUpdateResolver.resolve(deskServer: .release(local146), remoteFeed: .release(remote146b36)) == .available(remote146b36, source: .remoteFeed))
        #expect(MacUpdateResolver.resolve(deskServer: .noUpdate, remoteFeed: .release(remote147)) == .available(remote147, source: .remoteFeed))
        #expect(MacUpdateResolver.resolve(deskServer: nil, remoteFeed: .release(remote147)) == .available(remote147, source: .remoteFeed))
        #expect(MacUpdateResolver.resolve(deskServer: .release(local146), remoteFeed: .rejected("bad")) == .available(local146, source: .deskServer))
        #expect(MacUpdateResolver.resolve(deskServer: .unreachable("offline"), remoteFeed: .release(remote147)) == .available(remote147, source: .remoteFeed))
    }

    @Test("Without a candidate: rejection beats up-to-date, up-to-date beats unreachable")
    func noCandidateOutcomes() {
        #expect(MacUpdateResolver.resolve(deskServer: .noUpdate, remoteFeed: .rejected("tampered")) == .failed("tampered"))
        #expect(MacUpdateResolver.resolve(deskServer: .noUpdate, remoteFeed: .noUpdate) == .upToDate)
        #expect(MacUpdateResolver.resolve(deskServer: nil, remoteFeed: .noUpdate) == .upToDate)
        #expect(MacUpdateResolver.resolve(deskServer: .unreachable("offline"), remoteFeed: .noUpdate) == .upToDate)
        #expect(MacUpdateResolver.resolve(deskServer: .noUpdate, remoteFeed: .unreachable("offline")) == .upToDate)
        #expect(MacUpdateResolver.resolve(deskServer: .unreachable("a"), remoteFeed: .unreachable("b")) == .failed("a"))
        #expect(MacUpdateResolver.resolve(deskServer: nil, remoteFeed: .unreachable("b")) == .failed("b"))
        if case .failed = MacUpdateResolver.resolve(deskServer: nil, remoteFeed: nil) {} else {
            Issue.record("Expected failure when no source is available")
        }
    }

    @Test("Unpaired with an unpublished feed (404) is calmly up to date")
    func unpairedNotPublished() async {
        let signer = RemoteFixtures.Signer()
        let result = await MacUpdateResolver.resolve(
            deskServerFetch: nil,
            remoteFeedFetch: { .notPublished },
            context: RemoteFixtures.context(signer: signer)
        )
        #expect(result == .upToDate)
    }

    @Test("Unpaired picks a verified newer remote release")
    func unpairedRemoteRelease() async throws {
        let signer = RemoteFixtures.Signer()
        let signed = try signer.sign(RemoteFixtures.release())
        let data = try RemoteFixtures.json(signed)
        let result = await MacUpdateResolver.resolve(
            deskServerFetch: nil,
            remoteFeedFetch: { .manifest(data) },
            context: RemoteFixtures.context(signer: signer)
        )
        #expect(result == .available(signed, source: .remoteFeed))
    }

    @Test("Offline Desk Server plus remote feed outage fails only when every source failed")
    func offlineEverywhere() async {
        let signer = RemoteFixtures.Signer()
        let result = await MacUpdateResolver.resolve(
            deskServerFetch: { throw DeskAPIError.network("Desk Server offline") },
            remoteFeedFetch: { throw MacRemoteReleaseError.network("No internet") },
            context: RemoteFixtures.context(signer: signer)
        )
        #expect(result == .failed("Desk Server offline"))
    }

    @Test("Desk Server with nothing newer plus remote newer chooses remote; tampered remote is rejected")
    func localNoneRemoteNewerOrTampered() async throws {
        let signer = RemoteFixtures.Signer()
        let signed = try signer.sign(RemoteFixtures.release())
        let good = try RemoteFixtures.json(signed)
        let tampered = try RemoteFixtures.json(RemoteFixtures.tampered(signed, notes: "changed"))
        let context = RemoteFixtures.context(signer: signer)

        let chosen = await MacUpdateResolver.resolve(
            deskServerFetch: { MacReleaseResponse(available: false, release: nil) },
            remoteFeedFetch: { .manifest(good) },
            context: context
        )
        #expect(chosen == .available(signed, source: .remoteFeed))

        let rejected = await MacUpdateResolver.resolve(
            deskServerFetch: { MacReleaseResponse(available: false, release: nil) },
            remoteFeedFetch: { .manifest(tampered) },
            context: context
        )
        #expect(rejected == .failed(MacReleaseVerificationError.invalidSignature.localizedDescription))
    }

    @Test("Stale or incompatible remote manifests are ignored without verification noise")
    func staleRemoteIgnored() throws {
        let signer = RemoteFixtures.Signer()
        let context = RemoteFixtures.context(signer: signer, installed: ("1.4.6", 35))
        let unsignedSame = try RemoteFixtures.json(RemoteFixtures.release())
        #expect(MacUpdateResolver.evaluateRemoteFeed(.manifest(unsignedSame), context: context) == .noUpdate)

        let futureOS = RemoteFixtures.release(version: "1.5.0", build: 40)
        let incompatible = MacReleaseInfo(
            version: futureOS.version, build: futureOS.build, bundleId: futureOS.bundleId, minOsVersion: "99.0",
            arch: futureOS.arch, filename: futureOS.filename, sha256: futureOS.sha256, sizeBytes: futureOS.sizeBytes,
            publishedAt: futureOS.publishedAt, notes: futureOS.notes, downloadUrl: futureOS.downloadUrl, schema: futureOS.schema
        )
        #expect(MacUpdateResolver.evaluateRemoteFeed(.manifest(try RemoteFixtures.json(incompatible)), context: context) == .noUpdate)

        // Garbage from the feed is rejected (surfaced only to a user-initiated check).
        if case .rejected = MacUpdateResolver.evaluateRemoteFeed(.manifest(Data("<html>".utf8)), context: context) {} else {
            Issue.record("Expected malformed remote manifest to be rejected")
        }
    }

    @Test("Desk Server v1 evaluation is unchanged and refuses a v2 manifest")
    func deskServerEvaluation() throws {
        let signer = RemoteFixtures.Signer()
        let context = RemoteFixtures.context(signer: signer)
        let v1 = try signer.sign(RemoteFixtures.v1Release())
        #expect(MacUpdateResolver.evaluateDeskServer(MacReleaseResponse(available: true, release: v1), context: context) == .release(v1))
        #expect(MacUpdateResolver.evaluateDeskServer(MacReleaseResponse(available: false, release: nil), context: context) == .noUpdate)

        let v2 = try signer.sign(RemoteFixtures.release())
        if case .rejected = MacUpdateResolver.evaluateDeskServer(MacReleaseResponse(available: true, release: v2), context: context) {} else {
            Issue.record("Desk Server must not accept a v2 manifest")
        }
    }
}

// MARK: - Live client over a stubbed network

/// Routes requests by full URL string. Records every request so header leakage can be asserted.
private final class RemoteFeedStubProtocol: URLProtocol, @unchecked Sendable {
    enum Route: Sendable {
        case redirect(String)
        case body(Data, Int)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: Route] = [:]
    nonisolated(unsafe) private static var recorded: [URLRequest] = []

    static func install(_ newRoutes: [String: Route]) {
        lock.withLock {
            routes = newRoutes
            recorded = []
        }
    }

    static func requests() -> [URLRequest] {
        lock.withLock { recorded }
    }

    static func requestedHosts() -> [String] {
        requests().compactMap { $0.url?.host }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let route: Route? = Self.lock.withLock {
            Self.recorded.append(request)
            return Self.routes[url.absoluteString]
        }
        switch route {
        case .redirect(let target)?:
            guard let targetURL = URL(string: target),
                  let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            // Mirrors Apple's CustomHTTPProtocol sample: report the redirect, then end this load.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: response)
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        case .body(let data, let status)?:
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(data.count), "Content-Type": "application/octet-stream"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case nil:
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("Not Found".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@Suite("Mac remote update: release client over stubbed network", .serialized)
struct MacRemoteReleaseClientTests {
    static let assetHost = "https://release-assets.githubusercontent.com/github-production-release-asset/1?sp=r&sig=abc"
    static let zipAssetHost = "https://release-assets.githubusercontent.com/github-production-release-asset/2?sp=r&sig=def"

    private func client() -> MacRemoteReleaseClient {
        MacRemoteReleaseClient(feed: .standard, timeoutInterval: 10, protocolClasses: [RemoteFeedStubProtocol.self])
    }

    private func assertNoCredentialHeaders(_ requests: [URLRequest]) {
        #expect(!requests.isEmpty)
        for req in requests {
            let headers = req.allHTTPHeaderFields ?? [:]
            for name in headers.keys {
                let lower = name.lowercased()
                #expect(lower != "authorization")
                #expect(lower != "cookie")
                #expect(!lower.hasPrefix("x-desk"))
            }
        }
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("desk-remote-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    @Test("Fetches the manifest through an allowed GitHub asset redirect with no credential headers")
    func fetchFollowsAllowedRedirect() async throws {
        let manifest = Data(#"{"hello":"world"}"#.utf8)
        RemoteFeedStubProtocol.install([
            MacRemoteUpdateFeed.defaultManifestURLString: .redirect(Self.assetHost),
            Self.assetHost: .body(manifest, 200),
        ])
        let result = try await client().fetchLatestManifest()
        #expect(result == .manifest(manifest))
        #expect(RemoteFeedStubProtocol.requestedHosts() == ["github.com", "release-assets.githubusercontent.com"])
        assertNoCredentialHeaders(RemoteFeedStubProtocol.requests())
    }

    @Test("An oversized manifest body is refused at the 64 KiB cap")
    func fetchRefusesOversizedManifest() async throws {
        let big = Data(repeating: 0x20, count: MacReleaseManifestVerifier.maxRemoteManifestBytes + 1)
        RemoteFeedStubProtocol.install([MacRemoteUpdateFeed.defaultManifestURLString: .body(big, 200)])
        await #expect(throws: MacRemoteReleaseError.manifestTooLarge) {
            _ = try await client().fetchLatestManifest()
        }
    }

    @Test("HTTP 404 means the feed has not been published yet")
    func fetchNotPublished() async throws {
        RemoteFeedStubProtocol.install([:])
        #expect(try await client().fetchLatestManifest() == .notPublished)
    }

    @Test("Other HTTP errors surface as httpStatus")
    func fetchServerError() async throws {
        RemoteFeedStubProtocol.install([MacRemoteUpdateFeed.defaultManifestURLString: .body(Data(), 503)])
        await #expect(throws: MacRemoteReleaseError.httpStatus(503)) {
            _ = try await client().fetchLatestManifest()
        }
    }

    @Test("Redirects to untrusted hosts or HTTP downgrades fail closed and are never requested")
    func fetchRefusesBadRedirects() async throws {
        for target in ["https://evil.example/steal", "http://release-assets.githubusercontent.com/asset"] {
            RemoteFeedStubProtocol.install([
                MacRemoteUpdateFeed.defaultManifestURLString: .redirect(target),
                target: .body(Data("pwned".utf8), 200),
            ])
            await #expect(throws: MacRemoteReleaseError.redirectRefused) {
                _ = try await client().fetchLatestManifest()
            }
            #expect(RemoteFeedStubProtocol.requestedHosts() == ["github.com"])
        }
    }

    @Test("Downloads a release through an allowed redirect into a private file")
    func downloadFollowsAllowedRedirect() async throws {
        let payload = Data([0x50, 0x4B, 0x03, 0x04, 0x0A, 0x0B, 0x0C, 0x0D])
        let release = RemoteFixtures.release(sizeBytes: Int64(payload.count))
        RemoteFeedStubProtocol.install([
            RemoteFixtures.zipURL: .redirect(Self.zipAssetHost),
            Self.zipAssetHost: .body(payload, 200),
        ])
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("update.zip")

        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Double] = []
            func append(_ v: Double) { lock.withLock { values.append(v) } }
            var last: Double? { lock.withLock { values.last } }
        }
        let progress = ProgressBox()
        try await client().downloadRelease(release, to: dest) { progress.append($0) }

        #expect(try Data(contentsOf: dest) == payload)
        #expect(progress.last == 1.0)
        let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(RemoteFeedStubProtocol.requestedHosts() == ["github.com", "release-assets.githubusercontent.com"])
        assertNoCredentialHeaders(RemoteFeedStubProtocol.requests())
    }

    @Test("Download aborts when the body exceeds the signed sizeBytes and leaves no file")
    func downloadEnforcesSignedSize() async throws {
        let release = RemoteFixtures.release(sizeBytes: 4)
        RemoteFeedStubProtocol.install([RemoteFixtures.zipURL: .body(Data(repeating: 0x41, count: 64), 200)])
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("update.zip")
        await #expect(throws: (any Error).self) {
            try await client().downloadRelease(release, to: dest)
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }

    @Test("Download refuses an untrusted redirect and leaves no file")
    func downloadRefusesUntrustedRedirect() async throws {
        let release = RemoteFixtures.release()
        RemoteFeedStubProtocol.install([
            RemoteFixtures.zipURL: .redirect("https://evil.example/payload.zip"),
            "https://evil.example/payload.zip": .body(Data(repeating: 0x41, count: 8), 200),
        ])
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("update.zip")
        await #expect(throws: (any Error).self) {
            try await client().downloadRelease(release, to: dest)
        }
        #expect(RemoteFeedStubProtocol.requestedHosts() == ["github.com"])
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }

    @Test("Download refuses non-v2 or out-of-prefix releases before any network request")
    func downloadRejectsBadReleaseBeforeNetwork() async throws {
        RemoteFeedStubProtocol.install([:])
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("update.zip")
        for bad in [
            RemoteFixtures.v1Release(),
            RemoteFixtures.release(downloadUrl: "https://github.com/someone-else/repo/releases/download/x/Desk-1.4.6-macOS-universal.zip"),
            RemoteFixtures.release(schema: nil),
        ] {
            await #expect(throws: MacRemoteReleaseError.invalidDownloadURL) {
                try await client().downloadRelease(bad, to: dest)
            }
        }
        #expect(RemoteFeedStubProtocol.requests().isEmpty)
    }
}
