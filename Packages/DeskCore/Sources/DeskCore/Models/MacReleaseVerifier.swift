import CryptoKit
import Foundation

/// Fail-closed verification errors for Ed25519-signed macOS update manifests (`latest.json`).
public enum MacReleaseVerificationError: Error, LocalizedError, Equatable, Sendable {
    case malformedJSON(String)
    case missingSignature
    case invalidMetadata(String)
    case untrustedKey(String)
    case invalidTrustedKey(String)
    case malformedSignature
    case invalidSignature

    public var errorDescription: String? {
        switch self {
        case .malformedJSON(let detail):
            return "Update manifest JSON is malformed: \(detail)"
        case .missingSignature:
            return "Update manifest is missing a required Ed25519 signature. Refusing to trust unsigned update."
        case .invalidMetadata(let detail):
            return "Update manifest metadata failed validation: \(detail)"
        case .untrustedKey(let keyId):
            return "Update manifest was signed by an unrecognized key (\(keyId)). Refusing to install."
        case .invalidTrustedKey(let keyId):
            return "Configured update verification key (\(keyId)) is invalid."
        case .malformedSignature:
            return "Update manifest signature is malformed."
        case .invalidSignature:
            return "Update manifest Ed25519 signature verification failed. The release may have been tampered with."
        }
    }
}

/// Platform-agnostic, fail-closed Ed25519 verifier for Desk macOS update manifests.
///
/// Desk Server manifests (`latest.json`) use schema v1; the public HTTPS feed (`desk-mac-latest.json`)
/// uses schema v2. Each canonical payload starts with its schema name, so signatures never cross schemas.
///
/// Canonical signed message format (`desk-mac-release-v1`, UTF-8, LF-separated, no trailing newline):
/// ```
/// desk-mac-release-v1
/// bundleId=<bundleId>
/// version=<version>
/// build=<build>
/// minOsVersion=<minOsVersion>
/// arch=<sorted unique arch joined by ','>
/// filename=<filename>
/// downloadPath=<downloadPath>
/// sha256=<lowercase 64-hex sha256>
/// sizeBytes=<decimal sizeBytes>
/// keyId=<keyId>
/// signedAt=<ISO-8601 timestamp>
/// ```
///
/// Canonical signed message format (`desk-mac-release-v2`): identical field rules, except `downloadPath`
/// is replaced by `downloadUrl=<absolute https URL>` and `notesSha256=<lowercase hex SHA-256 of UTF-8 notes>`
/// follows `sizeBytes`:
/// ```
/// desk-mac-release-v2
/// bundleId=<bundleId>
/// version=<version>
/// build=<build>
/// minOsVersion=<minOsVersion>
/// arch=<sorted unique arch joined by ','>
/// filename=<filename>
/// downloadUrl=<downloadUrl>
/// sha256=<lowercase 64-hex sha256>
/// sizeBytes=<decimal sizeBytes>
/// notesSha256=<lowercase 64-hex sha256 of notes>
/// keyId=<keyId>
/// signedAt=<ISO-8601 timestamp>
/// ```
public enum MacReleaseManifestVerifier {
    public static let canonicalHeader = MacReleaseSchema.deskServerV1.rawValue
    public static let maxRemoteManifestBytes = 64 * 1024
    public static let maxAllowedZipBytes: Int64 = 250 * 1024 * 1024

    private static let allowedArchitectures: Set<String> = ["arm64", "x86_64"]

    /// Derives the canonical `ed25519-<16-hex>` key ID from a 32-byte raw Ed25519 public key.
    public static func keyId(forPublicKeyRaw rawPublicKey: Data) -> String {
        let digest = SHA256.hash(data: rawPublicKey)
        let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "ed25519-\(prefix)"
    }

    /// Validates all security-relevant release metadata fields and returns the exact canonical UTF-8 payload
    /// covered by the Ed25519 signature. Fails closed if any field is missing, malformed, or contains line breaks.
    public static func canonicalPayload(for release: MacReleaseInfo) throws -> Data {
        guard let rawKeyId = release.keyId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKeyId.isEmpty,
              let rawSignedAt = release.signedAt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawSignedAt.isEmpty
        else {
            throw MacReleaseVerificationError.missingSignature
        }

        guard release.bundleId == MacReleaseInfo.expectedBundleId else {
            throw MacReleaseVerificationError.invalidMetadata("unexpected bundleId '\(release.bundleId)'")
        }
        guard MacReleaseInfo.parseVersionComponents(release.version) != nil else {
            throw MacReleaseVerificationError.invalidMetadata("invalid version '\(release.version)'")
        }
        guard release.build > 0 else {
            throw MacReleaseVerificationError.invalidMetadata("invalid build \(release.build)")
        }
        guard MacReleaseInfo.parseVersionComponents(release.minOsVersion) != nil else {
            throw MacReleaseVerificationError.invalidMetadata("invalid minOsVersion '\(release.minOsVersion)'")
        }
        guard !release.arch.isEmpty,
              Set(release.arch).count == release.arch.count,
              release.arch.allSatisfy({ allowedArchitectures.contains($0) })
        else {
            throw MacReleaseVerificationError.invalidMetadata("invalid arch list")
        }
        guard isValidZipFilename(release.filename) else {
            throw MacReleaseVerificationError.invalidMetadata("invalid filename '\(release.filename)'")
        }
        guard let schema = release.releaseSchema else {
            throw MacReleaseVerificationError.invalidMetadata(
                "manifest must carry exactly one of downloadPath (v1) or downloadUrl with schema v2"
            )
        }
        let locationField: (String, String)
        switch schema {
        case .deskServerV1:
            guard let path = release.downloadPath, release.hasValidDownloadPath else {
                throw MacReleaseVerificationError.invalidMetadata("invalid downloadPath '\(release.downloadPath ?? "")'")
            }
            locationField = ("downloadPath", path)
        case .remoteV2:
            guard let url = release.downloadUrl,
                  MacRemoteUpdateFeed.isStructurallyValidDownloadURL(url, filename: release.filename)
            else {
                throw MacReleaseVerificationError.invalidMetadata("invalid downloadUrl '\(release.downloadUrl ?? "")'")
            }
            locationField = ("downloadUrl", url)
        }
        guard let normalizedSHA256 = release.normalizedSHA256 else {
            throw MacReleaseVerificationError.invalidMetadata("invalid sha256 digest")
        }
        guard release.sizeBytes > 0, release.sizeBytes <= maxAllowedZipBytes else {
            throw MacReleaseVerificationError.invalidMetadata("invalid sizeBytes \(release.sizeBytes)")
        }
        guard isValidKeyId(rawKeyId) else {
            throw MacReleaseVerificationError.invalidMetadata("invalid keyId")
        }
        guard isValidISO8601Timestamp(rawSignedAt) else {
            throw MacReleaseVerificationError.invalidMetadata("invalid signedAt timestamp")
        }

        let sortedArch = release.arch.sorted().joined(separator: ",")
        var fields: [(String, String)] = [
            ("bundleId", release.bundleId),
            ("version", release.version),
            ("build", String(release.build)),
            ("minOsVersion", release.minOsVersion),
            ("arch", sortedArch),
            ("filename", release.filename),
            locationField,
            ("sha256", normalizedSHA256),
            ("sizeBytes", String(release.sizeBytes)),
        ]
        if schema == .remoteV2 {
            fields.append(("notesSha256", release.notesSHA256))
        }
        fields.append(("keyId", rawKeyId))
        fields.append(("signedAt", rawSignedAt))

        for (name, value) in fields {
            if value.contains("\n") || value.contains("\r") {
                throw MacReleaseVerificationError.invalidMetadata("newline disallowed in \(name)")
            }
        }

        var lines: [String] = [schema.rawValue]
        lines.reserveCapacity(fields.count + 1)
        for (name, value) in fields {
            lines.append("\(name)=\(value)")
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// Verifies an Ed25519-signed `MacReleaseInfo` against a map of trusted `[keyId: base64RawPublicKey]`.
    public static func verify(
        release: MacReleaseInfo,
        trustedPublicKeysById: [String: String]
    ) throws {
        guard let rawSignature = release.signature?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawSignature.isEmpty,
              let rawKeyId = release.keyId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKeyId.isEmpty,
              let rawSignedAt = release.signedAt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawSignedAt.isEmpty
        else {
            throw MacReleaseVerificationError.missingSignature
        }

        let payload = try canonicalPayload(for: release)

        guard let publicKeyBase64 = trustedPublicKeysById[rawKeyId]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !publicKeyBase64.isEmpty
        else {
            throw MacReleaseVerificationError.untrustedKey(rawKeyId)
        }

        guard let publicKeyData = Data(base64Encoded: publicKeyBase64),
              publicKeyData.count == 32,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
        else {
            throw MacReleaseVerificationError.invalidTrustedKey(rawKeyId)
        }

        guard let signatureData = Data(base64Encoded: rawSignature),
              signatureData.count == 64
        else {
            throw MacReleaseVerificationError.malformedSignature
        }

        guard publicKey.isValidSignature(signatureData, for: payload) else {
            throw MacReleaseVerificationError.invalidSignature
        }
    }

    /// Verifies a release for a specific source: the manifest schema must match the source, a remote
    /// `downloadUrl` must start with `feed.allowedDownloadPrefix`, and the Ed25519 signature must verify.
    public static func verify(
        release: MacReleaseInfo,
        from source: MacUpdateSource,
        feed: MacRemoteUpdateFeed?,
        trustedPublicKeysById: [String: String]
    ) throws {
        guard release.releaseSchema == source.requiredSchema else {
            throw MacReleaseVerificationError.invalidMetadata(
                "\(source == .deskServer ? "Desk Server" : "Remote feed") manifests must use \(source.requiredSchema.rawValue)"
            )
        }
        if source == .remoteFeed {
            guard let feed else {
                throw MacReleaseVerificationError.invalidMetadata("remote update feed is not configured")
            }
            guard let url = release.downloadUrl, feed.allowsDownloadURL(url, filename: release.filename) else {
                throw MacReleaseVerificationError.invalidMetadata("downloadUrl is outside the allowed release prefix")
            }
        }
        try verify(release: release, trustedPublicKeysById: trustedPublicKeysById)
    }

    /// Decodes a raw remote `desk-mac-latest.json` (a bare release object) and verifies it strictly as a
    /// remote-feed v2 manifest confined to `feed.allowedDownloadPrefix`.
    public static func decodeAndVerifyRemoteManifest(
        from data: Data,
        feed: MacRemoteUpdateFeed,
        trustedPublicKeysById: [String: String]
    ) throws -> MacReleaseInfo {
        let release = try decodeRemoteManifest(from: data)
        try verify(release: release, from: .remoteFeed, feed: feed, trustedPublicKeysById: trustedPublicKeysById)
        return release
    }

    /// Decodes a raw remote manifest without verifying it. Callers must verify before trusting any field.
    public static func decodeRemoteManifest(from data: Data) throws -> MacReleaseInfo {
        guard data.count <= maxRemoteManifestBytes else {
            throw MacReleaseVerificationError.malformedJSON("manifest exceeds \(maxRemoteManifestBytes) bytes")
        }
        do {
            return try JSONDecoder().decode(MacReleaseInfo.self, from: data)
        } catch {
            throw MacReleaseVerificationError.malformedJSON(error.localizedDescription)
        }
    }

    /// Decodes raw `GET /api/releases/mac/latest` JSON and verifies the Ed25519 signature when `available == true`.
    public static func decodeAndVerifyResponse(
        from data: Data,
        trustedPublicKeysById: [String: String]
    ) throws -> MacReleaseResponse {
        let response: MacReleaseResponse
        do {
            response = try JSONDecoder().decode(MacReleaseResponse.self, from: data)
        } catch {
            throw MacReleaseVerificationError.malformedJSON(error.localizedDescription)
        }

        if response.available {
            guard let release = response.release else {
                throw MacReleaseVerificationError.invalidMetadata("available=true without release object")
            }
            try verify(release: release, from: .deskServer, feed: nil, trustedPublicKeysById: trustedPublicKeysById)
        }
        return response
    }

    /// Signs a `MacReleaseInfo` using an Ed25519 private key and returns a copy populated with `signature`, `keyId`, and `signedAt`.
    public static func sign(
        release: MacReleaseInfo,
        privateKey: Curve25519.Signing.PrivateKey,
        keyId: String? = nil,
        signedAt: String = ISO8601DateFormatter().string(from: Date())
    ) throws -> MacReleaseInfo {
        let resolvedKeyId = keyId ?? Self.keyId(forPublicKeyRaw: privateKey.publicKey.rawRepresentation)
        let unsignedWithMeta = MacReleaseInfo(
            version: release.version,
            build: release.build,
            bundleId: release.bundleId,
            minOsVersion: release.minOsVersion,
            arch: release.arch,
            filename: release.filename,
            sha256: release.sha256,
            sizeBytes: release.sizeBytes,
            publishedAt: release.publishedAt,
            notes: release.notes,
            downloadPath: release.downloadPath,
            downloadUrl: release.downloadUrl,
            schema: release.schema,
            signature: nil,
            keyId: resolvedKeyId,
            signedAt: signedAt
        )
        let payload = try canonicalPayload(for: unsignedWithMeta)
        let sig = try privateKey.signature(for: payload)
        return MacReleaseInfo(
            version: release.version,
            build: release.build,
            bundleId: release.bundleId,
            minOsVersion: release.minOsVersion,
            arch: release.arch,
            filename: release.filename,
            sha256: release.sha256,
            sizeBytes: release.sizeBytes,
            publishedAt: release.publishedAt,
            notes: release.notes,
            downloadPath: release.downloadPath,
            downloadUrl: release.downloadUrl,
            schema: release.schema,
            signature: sig.base64EncodedString(),
            keyId: resolvedKeyId,
            signedAt: signedAt
        )
    }

    private static func isValidZipFilename(_ name: String) -> Bool {
        guard name.hasSuffix(".zip"),
              !name.isEmpty,
              !name.hasPrefix("."),
              !name.contains("..")
        else {
            return false
        }
        for byte in name.utf8 {
            let isAlphaNum = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
            let isSafePunct = byte == 0x2D || byte == 0x2E || byte == 0x5F
            if !(isAlphaNum || isSafePunct) {
                return false
            }
        }
        return true
    }

    private static func isValidKeyId(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 64 else { return false }
        for byte in raw.utf8 {
            let isAlphaNum = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
            let isSafePunct = byte == 0x2D || byte == 0x2E || byte == 0x5F
            if !(isAlphaNum || isSafePunct) {
                return false
            }
        }
        return true
    }

    private static func isValidISO8601Timestamp(_ raw: String) -> Bool {
        guard !raw.contains("\n"), !raw.contains("\r") else { return false }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if fractional.date(from: raw) != nil {
            return true
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw) != nil
    }
}
