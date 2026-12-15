import CryptoKit
import Darwin
import Foundation

/// Signed manifest schemas. The schema is part of the signed canonical payload, so a signature made
/// for one schema can never verify as the other.
public enum MacReleaseSchema: String, Sendable, Equatable {
    /// Desk Server (`GET /api/releases/mac/latest`): authenticated `downloadPath` on the paired server.
    case deskServerV1 = "desk-mac-release-v1"
    /// Public HTTPS release feed (`desk-mac-latest.json`): signed absolute `downloadUrl`.
    case remoteV2 = "desk-mac-release-v2"
}

/// Where a candidate macOS update was discovered. Each source accepts exactly one manifest schema.
public enum MacUpdateSource: String, Sendable, Equatable {
    case deskServer
    case remoteFeed

    public var requiredSchema: MacReleaseSchema {
        switch self {
        case .deskServer: return .deskServerV1
        case .remoteFeed: return .remoteV2
        }
    }
}

/// Metadata describing a staged Universal macOS build, served either by Desk v2 at
/// `GET /api/releases/mac/latest` (schema v1) or by a public signed release feed (schema v2).
public struct MacReleaseInfo: Codable, Sendable, Equatable {
    public static let defaultBundleId = "dev.jn04.desk.mac"
    public static var expectedBundleId: String {
        if let id = Bundle.main.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty,
           !id.hasPrefix("com.apple.dt.")
        {
            return id
        }
        return defaultBundleId
    }
    public static let requiredDownloadPathPrefix = "/api/releases/mac/"

    public let version: String
    public let build: Int
    public let bundleId: String
    public let minOsVersion: String
    public let arch: [String]
    public let filename: String
    public let sha256: String
    public let sizeBytes: Int64
    public let publishedAt: String
    public let notes: String
    /// Schema v1 only: path beneath `/api/releases/mac/` on the paired Desk Server.
    public let downloadPath: String?
    /// Schema v2 only: absolute HTTPS URL of the release `.zip`, bound by the signature.
    public let downloadUrl: String?
    /// Explicit schema marker. Optional for v1 (legacy manifests omit it), required for v2.
    public let schema: String?
    public let signature: String?
    public let keyId: String?
    public let signedAt: String?

    public init(
        version: String,
        build: Int,
        bundleId: String,
        minOsVersion: String,
        arch: [String],
        filename: String,
        sha256: String,
        sizeBytes: Int64,
        publishedAt: String,
        notes: String = "",
        downloadPath: String? = nil,
        downloadUrl: String? = nil,
        schema: String? = nil,
        signature: String? = nil,
        keyId: String? = nil,
        signedAt: String? = nil
    ) {
        self.version = version
        self.build = build
        self.bundleId = bundleId
        self.minOsVersion = minOsVersion
        self.arch = arch
        self.filename = filename
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.publishedAt = publishedAt
        self.notes = notes
        self.downloadPath = downloadPath
        self.downloadUrl = downloadUrl
        self.schema = schema
        self.signature = signature
        self.keyId = keyId
        self.signedAt = signedAt
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case build
        case bundleId
        case minOsVersion
        case arch
        case filename
        case sha256
        case sizeBytes
        case publishedAt
        case notes
        case downloadPath
        case downloadUrl
        case schema
        case signature
        case keyId
        case signedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        build = try c.decode(Int.self, forKey: .build)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        minOsVersion = try c.decode(String.self, forKey: .minOsVersion)
        arch = try c.decode([String].self, forKey: .arch)
        filename = try c.decode(String.self, forKey: .filename)
        sha256 = try c.decode(String.self, forKey: .sha256)
        sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
        publishedAt = try c.decode(String.self, forKey: .publishedAt)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        downloadPath = try c.decodeIfPresent(String.self, forKey: .downloadPath)
        downloadUrl = try c.decodeIfPresent(String.self, forKey: .downloadUrl)
        schema = try c.decodeIfPresent(String.self, forKey: .schema)
        signature = try c.decodeIfPresent(String.self, forKey: .signature)
        keyId = try c.decodeIfPresent(String.self, forKey: .keyId)
        signedAt = try c.decodeIfPresent(String.self, forKey: .signedAt)
    }

    /// Compact human-readable version and build label, e.g. `1.0.2 (5)`.
    public var displayVersion: String {
        "\(version) (\(build))"
    }

    /// Lowercase 64-character hex digest when `sha256` is strictly well-formed, otherwise `nil`.
    public var normalizedSHA256: String? {
        let bytes = Array(sha256.utf8)
        guard bytes.count == 64 else { return nil }
        for b in bytes {
            let isDigit = b >= 0x30 && b <= 0x39
            let isUpperHex = b >= 0x41 && b <= 0x46
            let isLowerHex = b >= 0x61 && b <= 0x66
            if !(isDigit || isUpperHex || isLowerHex) {
                return nil
            }
        }
        return sha256.lowercased()
    }

    /// True iff `downloadPath` strictly stays beneath `/api/releases/mac/` with no traversal or injection.
    public var hasValidDownloadPath: Bool {
        guard let downloadPath else { return false }
        return Self.isValidDownloadPath(downloadPath)
    }

    /// The manifest schema implied by its download location, or `nil` when ambiguous or inconsistent.
    /// Exactly one of `downloadPath` (v1) or `downloadUrl` (v2) must be present; v2 must also declare
    /// `schema == "desk-mac-release-v2"`, and a v1 manifest may only declare the v1 schema.
    public var releaseSchema: MacReleaseSchema? {
        switch (downloadPath, downloadUrl) {
        case (.some, nil):
            guard schema == nil || schema == MacReleaseSchema.deskServerV1.rawValue else { return nil }
            return .deskServerV1
        case (nil, .some):
            guard schema == MacReleaseSchema.remoteV2.rawValue else { return nil }
            return .remoteV2
        default:
            return nil
        }
    }

    /// Short user-facing label for where this release downloads from.
    public var sourceDisplayName: String {
        switch releaseSchema {
        case .deskServerV1:
            return "Desk Server"
        case .remoteV2:
            let host = downloadUrl.flatMap { URL(string: $0)?.host?.lowercased() } ?? ""
            if host == "github.com" { return "GitHub Releases" }
            return host.isEmpty ? "Release feed" : host
        case nil:
            return "Unknown source"
        }
    }

    /// Lowercase hex SHA-256 of the UTF-8 release notes, bound into the v2 signature.
    public var notesSHA256: String {
        MacReleaseInfo.sha256Hex(Data(notes.utf8))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Validates that a server-supplied release download path is strictly confined to `/api/releases/mac/`.
    public static func isValidDownloadPath(_ raw: String) -> Bool {
        guard raw.hasPrefix(requiredDownloadPathPrefix) else { return false }
        let suffix = String(raw.dropFirst(requiredDownloadPathPrefix.count))
        guard !suffix.isEmpty else { return false }
        guard !raw.contains("://"),
              !raw.contains("?"),
              !raw.contains("#"),
              !raw.contains("\\"),
              !raw.contains("%"),
              !raw.contains("//")
        else {
            return false
        }

        let segments = suffix.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }

        for segment in segments {
            guard !segment.isEmpty, segment != ".", segment != ".." else {
                return false
            }
            for byte in segment.utf8 {
                let isAlphaNum = (byte >= 0x30 && byte <= 0x39)
                    || (byte >= 0x41 && byte <= 0x5A)
                    || (byte >= 0x61 && byte <= 0x7A)
                let isSafePunct = byte == 0x2D || byte == 0x2E || byte == 0x5F // '-', '.', '_'
                if !(isAlphaNum || isSafePunct) {
                    return false
                }
            }
        }
        return true
    }

    /// Parses a strict dot-separated non-negative integer version string (e.g. `1.0.2`, `15.0`).
    /// Returns `nil` for empty, negative, whitespace-padded, or non-numeric strings.
    public static func parseVersionComponents(_ raw: String) -> [Int]? {
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty else { return nil }
            for byte in part.utf8 {
                guard byte >= 0x30 && byte <= 0x39 else { return nil }
            }
            guard let val = Int(part), val >= 0 else { return nil }
            nums.append(val)
        }
        return nums
    }

    /// Compares two dot-separated numeric version strings (`-1`, `0`, `1`), returning `nil` if malformed.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> Int? {
        guard let left = parseVersionComponents(lhs),
              let right = parseVersionComponents(rhs)
        else {
            return nil
        }
        let maxCount = max(left.count, right.count)
        for i in 0..<maxCount {
            let l = i < left.count ? left[i] : 0
            let r = i < right.count ? right[i] : 0
            if l != r {
                return l < r ? -1 : 1
            }
        }
        return 0
    }

    /// Returns true iff this release targets the running bundle ID and is strictly newer than the
    /// provided installed marketing version and build number. Fails closed (`false`) on malformed inputs.
    public func isNewer(thanVersion currentVersion: String, build currentBuild: Int) -> Bool {
        guard bundleId == Self.expectedBundleId else { return false }
        guard build > 0, currentBuild >= 0 else { return false }
        guard let cmp = Self.compareVersions(version, currentVersion) else { return false }
        if cmp != 0 {
            return cmp > 0
        }
        return build > currentBuild
    }

    /// Returns true iff the host OS version meets or exceeds `minOsVersion`. Fails closed on malformed strings.
    public func isCompatibleWithOSVersion(_ currentOSVersion: String) -> Bool {
        guard let cmp = Self.compareVersions(currentOSVersion, minOsVersion) else { return false }
        return cmp >= 0
    }
}

/// Response envelope for `GET /api/releases/mac/latest`.
public struct MacReleaseResponse: Codable, Sendable, Equatable {
    public let available: Bool
    public let release: MacReleaseInfo?

    public init(available: Bool, release: MacReleaseInfo?) {
        self.available = available
        self.release = release
    }
}

/// Fail-closed cleanup utility for orphaned `desk-update-*` staging directories in `temporaryDirectory`.
/// Uses `lstat` so symlinks are never followed or deleted.
public enum MacUpdateStagingCleaner {
    public static let stagingDirectoryPrefix = "desk-update-"
    public static let defaultMaxAgeSeconds: TimeInterval = 3600

    @discardableResult
    public static func cleanupStaleDirectories(
        in baseDirectory: URL = FileManager.default.temporaryDirectory,
        olderThan maxAgeSeconds: TimeInterval = defaultMaxAgeSeconds,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> Int {
        guard maxAgeSeconds >= 0 else { return 0 }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        let cutoffEpoch = now.timeIntervalSince1970 - maxAgeSeconds
        var removedCount = 0

        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix(stagingDirectoryPrefix),
                  name.count > stagingDirectoryPrefix.count
            else {
                continue
            }

            var st = stat()
            guard lstat(entry.path, &st) == 0 else { continue }
            // Strictly remove real directories only; never touch regular files or symlinks.
            guard (st.st_mode & S_IFMT) == S_IFDIR else { continue }

            let modifiedEpoch = TimeInterval(st.st_mtimespec.tv_sec)
                + (TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0)
            guard modifiedEpoch < cutoffEpoch else { continue }

            do {
                try fileManager.removeItem(at: entry)
                removedCount += 1
            } catch {
                // Best-effort cleanup: leave locked or race-deleted directories untouched.
            }
        }

        return removedCount
    }
}
