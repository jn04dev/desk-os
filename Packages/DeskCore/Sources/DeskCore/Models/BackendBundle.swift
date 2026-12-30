import CryptoKit
import Darwin
import Foundation

/// The list of backend files that `scripts/embed-backend.sh` puts into Desk.app, written after they were signed.
public struct BackendBundleManifest: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            /// A program for Apple silicon.
            case helper
            case data
        }

        /// From the `Contents` folder of the app.
        public let path: String
        public let kind: Kind
        public let sha256: String
    }

    public let schema: Int
    /// Changes with every change of the server, of Node or of Herdr.
    public let build: String
    public let nodeVersion: String
    public let herdrVersion: String
    public let serverCommit: String
    public let files: [File]
}

/// Who signed a program.
public enum CodeSigner: Sendable, Equatable {
    /// Nobody in particular: a build made on somebody's own Mac.
    case adHoc
    /// An Apple developer team, checked against Apple's certificates.
    case team(String)
    /// Another certificate, by its fingerprint.
    case certificate(String)
}

/// The backend inside a Desk.app: Desk Server, the Node that runs it (JND-207) and Herdr (JND-216).
public enum BackendBundle {
    public static let manifestPath = "Resources/backend-manifest.json"
    public static let nodePath = "Helpers/node"
    public static let herdrPath = "Helpers/herdr"
    public static let serverPath = "Resources/desk-server/server.mjs"
    static let supportedSchema = 1

    /// Nil when the app has no backend built in, as every release up to 1.6.
    public static func manifest(contentsFolder: URL) throws -> BackendBundleManifest? {
        let url = contentsFolder.appendingPathComponent(manifestPath)
        guard kind(of: url) != nil else { return nil }
        guard isRegularFile(url),
              let manifest = try? JSONDecoder().decode(BackendBundleManifest.self, from: Data(contentsOf: url)),
              manifest.schema == supportedSchema, !manifest.build.isEmpty
        else { throw BackendBundleError.manifestInvalid }
        return manifest
    }

    /// Checks the backend of a downloaded Desk.app, before that app replaces this one.
    ///
    /// Only for Apple silicon. On an Intel Mac this returns at once: nothing there needs the helpers, so nothing
    /// there may be refused for them.
    /// - Parameters:
    ///   - isRequired: This Desk has a backend built in, so an update without one would take it away.
    ///   - signer: Who signed the program or app at a place. Throws when its signature is not valid.
    public static func validateUpdate(
        app: URL, host: MacCPUArchitecture, isRequired: Bool, signer: (URL) throws -> CodeSigner
    ) throws {
        guard DeskBackendArchitecture.role(of: host) == .hub else { return }
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let folder = contents.appendingPathComponent(DeskBackendArchitecture.helpersFolderName, isDirectory: true)
        guard [nil, S_IFDIR].contains(kind(of: folder)) else { throw BackendBundleError.unexpected(folder.lastPathComponent) }
        let helpers = try DeskBackendArchitecture.helperFiles(in: contents)
        guard let manifest = try manifest(contentsFolder: contents) else {
            guard helpers.isEmpty else { throw BackendBundleError.manifestInvalid }
            try refuseLinks(in: folder)
            guard !isRequired else { throw BackendBundleError.missing("backend") }
            return
        }

        let listed = Dictionary(manifest.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        guard listed.count == manifest.files.count, listed[nodePath]?.kind == .helper, listed[herdrPath]?.kind == .helper,
              listed[serverPath] != nil
        else { throw BackendBundleError.manifestInvalid }
        for file in manifest.files {
            guard isPlainPath(file.path), (file.kind == .helper) == file.path.hasPrefix("Helpers/") else {
                throw BackendBundleError.manifestInvalid
            }
            try check(file, at: contents.appendingPathComponent(file.path))
        }
        if let extra = helpers.first(where: { helper in
            !manifest.files.contains { samePlace(contents.appendingPathComponent($0.path), helper) }
        }) {
            throw BackendBundleError.unexpected(extra.lastPathComponent)
        }
        try refuseLinks(in: folder)

        let owner = try signer(app)
        for helper in helpers {
            guard try signer(helper) == owner else { throw BackendBundleError.otherSigner(helper.lastPathComponent) }
        }
    }

    /// `helperFiles` returns plain files only, so a link among them would pass unseen.
    private static func refuseLinks(in folder: URL) throws {
        guard kind(of: folder) != nil else { return }
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let item = folder.appendingPathComponent(path)
            guard let kind = kind(of: item), kind == S_IFDIR || kind == S_IFREG else {
                throw BackendBundleError.unexpected(item.lastPathComponent)
            }
        }
    }

    private static func check(_ file: BackendBundleManifest.File, at url: URL) throws {
        let name = url.lastPathComponent
        guard kind(of: url) != nil else { throw BackendBundleError.missing(name) }
        guard isRegularFile(url) else { throw BackendBundleError.damaged(name) }
        // Before the checksum, so that a program for the wrong processor is named as that.
        if file.kind == .helper {
            guard let architectures = try? MachOArchitectureReader.architectures(ofFileAt: url) else {
                throw BackendBundleError.damaged(name)
            }
            guard architectures.contains(DeskBackendArchitecture.helperArchitecture) else {
                throw DeskUpdateArchitectureError.helperCannotRun(name)
            }
        }
        guard try sha256(of: url) == file.sha256.lowercased() else { throw BackendBundleError.damaged(name) }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isPlainPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func samePlace(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }

    /// The type of what is at `url` itself, not of what a link there points to.
    private static func kind(of url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private static func isRegularFile(_ url: URL) -> Bool { kind(of: url) == S_IFREG }
}

public enum BackendBundleError: Error, LocalizedError, Equatable, Sendable {
    case manifestInvalid
    case missing(String)
    case damaged(String)
    case unexpected(String)
    case otherSigner(String)

    public var errorDescription: String? {
        switch self {
        case .manifestInvalid: return "Update has no valid list of its helper files."
        case .missing(let name): return "Update helper \(name) is missing."
        case .damaged(let name): return "Update helper \(name) is damaged."
        case .unexpected(let name): return "Update contains the unknown helper \(name)."
        case .otherSigner(let name): return "Update helper \(name) is not signed by the signer of Desk."
        }
    }
}
