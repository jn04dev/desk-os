import Foundation
import Testing

/// Reads macOS app sources for static guard tests. SwiftUI and AppKit cannot run inside `swift test`, so
/// these tests pin source-level choices instead (blank-Feed eager stack, JND-120 Core Animation pulses).
enum MacSourceGuard {
    /// The repository root (Tests/DeskCoreTests/<this file> -> repo root).
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // DeskCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // DeskCore
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent() // repo root

    /// The file at `relativePath` from the repo root, with `//` and `/* */` comments removed so comments
    /// never affect the assertions.
    static func strippedSource(_ relativePath: String) throws -> String {
        let source = try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
        return stripComments(source)
    }

    /// The comment-free source of `struct <name>` (declaration through its balanced closing brace) in
    /// `relativePath`. String literals in the guarded views contain no braces or comment markers.
    static func structSource(named name: String, in relativePath: String) throws -> String {
        let source = try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
        let declaration = try #require(
            source.range(of: #"struct\s+"# + name + #"\b"#, options: .regularExpression),
            "\(name) not found in \(relativePath)"
        )
        let stripped = stripComments(String(source[declaration.lowerBound...]))
        var depth = 0
        var sawOpen = false
        var end = stripped.endIndex
        for index in stripped.indices {
            let ch = stripped[index]
            if ch == "{" {
                depth += 1
                sawOpen = true
            } else if ch == "}" {
                depth -= 1
                if sawOpen && depth == 0 {
                    end = stripped.index(after: index)
                    break
                }
            }
        }
        #expect(sawOpen && depth == 0, "\(name) braces did not balance")
        return String(stripped[..<end])
    }

    /// Every `.swift` file under `relativeFolder`, as paths relative to the repo root.
    static func swiftFiles(under relativeFolder: String) throws -> [String] {
        let folder = repoRoot.appendingPathComponent(relativeFolder)
        let enumerator = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        let rootPath = repoRoot.standardizedFileURL.path + "/"
        return enumerator.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
            .map { $0.standardizedFileURL.path.replacingOccurrences(of: rootPath, with: "") }
            .sorted()
    }

    static func stripComments(_ text: String) -> String {
        let noBlock = text.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        return noBlock.replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
    }
}
