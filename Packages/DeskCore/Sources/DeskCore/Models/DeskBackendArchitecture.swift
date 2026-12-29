import Darwin
import Foundation

/// What a Mac does in a Desk setup.
public enum MacHostRole: Sendable, Equatable {
    /// Can run the agents, Herdr and Desk Server itself. It may still connect to another hub.
    case hub
    /// Shows and steers agents that run on a hub. Needs nothing installed but Desk.
    case remoteClient
}

/// The one place for the rule "Apple silicon is the hub, Intel is a remote" (Jake, 2026-12-29).
///
/// The Desk window is Universal. The helper programs behind it (Desk Server, Node, Herdr) are built for Apple
/// silicon only, so nothing on an Intel Mac may ask for them.
public enum DeskBackendArchitecture {
    public static let helperArchitecture: MacCPUArchitecture = .arm64

    /// Where a Desk.app that has the helpers built in keeps them, from the bundle's `Contents` folder.
    public static let helpersFolderName = "Helpers"

    /// The processor of this Mac, also when Desk itself runs translated by Rosetta.
    public static let currentHost: MacCPUArchitecture = {
        var isAppleSilicon: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &isAppleSilicon, &size, nil, 0) == 0, isAppleSilicon == 1 {
            return .arm64
        }
        #if arch(arm64)
        return .arm64
        #else
        return .x86_64
        #endif
    }()

    public static func role(of host: MacCPUArchitecture) -> MacHostRole {
        host == helperArchitecture ? .hub : .remoteClient
    }

    /// Checks a downloaded Desk.app for this Mac: the app itself must run here, and on a hub every helper in it
    /// must too. On an Intel Mac the helpers are never opened, whatever they are. A Desk.app without helpers
    /// (every release up to 1.6) passes on both.
    public static func validateUpdate(contentsFolder: URL, executable: URL, host: MacCPUArchitecture) throws {
        guard try MachOArchitectureReader.architectures(ofFileAt: executable).contains(host) else {
            throw DeskUpdateArchitectureError.appCannotRun(host)
        }
        guard role(of: host) == .hub else { return }
        for helper in try helperFiles(in: contentsFolder) {
            let architectures: Set<MacCPUArchitecture>
            do {
                architectures = try MachOArchitectureReader.architectures(ofFileAt: helper)
            } catch MachOReadError.notMachO {
                continue // a script or a data file
            }
            guard architectures.contains(helperArchitecture) else {
                throw DeskUpdateArchitectureError.helperCannotRun(helper.lastPathComponent)
            }
        }
    }

    /// Every file in the helpers folder of the bundle's `Contents` folder.
    static func helperFiles(in contentsFolder: URL) throws -> [URL] {
        let folder = contentsFolder.appendingPathComponent(helpersFolderName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        var unreadable: Error?
        let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            errorHandler: { _, error in
                unreadable = error
                return false
            }
        )
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { files.append(url) }
        }
        if let unreadable { throw unreadable }
        return files
    }
}

public enum DeskUpdateArchitectureError: Error, LocalizedError, Equatable, Sendable {
    case appCannotRun(MacCPUArchitecture)
    case helperCannotRun(String)

    public var errorDescription: String? {
        switch self {
        case .appCannotRun(let host):
            return "Update binary does not contain the \(host.rawValue) slice required by this Mac."
        case .helperCannotRun(let name):
            return "Update helper \(name) does not contain the \(DeskBackendArchitecture.helperArchitecture.rawValue) slice required by this Mac."
        }
    }
}
