import CryptoKit
@testable import DeskCore
import Foundation
import Testing

/// Release notes and the changelog inside the apps (JND-195).
@Suite("Release changelog")
struct ReleaseChangelogTests {
    private typealias Section = ReleaseChangelogSection

    // MARK: - Categorized notes

    @Test("Categories keep their order, their bullets and their kind", arguments: ["##", "###"])
    func categorizedNotes(mark: String) {
        let notes = """
        \(mark) New Features

        - File Map
        * Sidebar groups

        \(mark) Bug Fixes
        - The Feed stays still

        \(mark) Improvements
        + Larger window
        \(mark) Security
        • New keys
        """
        let sections = ReleaseChangelogParser.sections(from: notes)
        #expect(sections == [
            Section(title: "New Features", items: ["File Map", "Sidebar groups"]),
            Section(title: "Bug Fixes", items: ["The Feed stays still"]),
            Section(title: "Improvements", items: ["Larger window"]),
            Section(title: "Security", items: ["New keys"]),
        ])
        #expect(sections.map(\.category) == [.newFeatures, .bugFixes, .improvements, .other])
    }

    @Test("Other spellings of a category are the same category", arguments: [
        ("## new features", "New Features"), ("# Added", "New Features"), ("## Bug fixes:", "Bug Fixes"),
        ("### Fixes ###", "Bug Fixes"), ("## IMPROVEMENTS", "Improvements"),
    ])
    func spellings(heading: String, title: String) {
        #expect(ReleaseChangelogParser.sections(from: "\(heading)\n- One") == [Section(title: title, items: ["One"])])
    }

    @Test("A category that comes twice is shown once, and one without bullets not at all")
    func repeatedAndEmptyCategories() {
        let notes = "# Desk 1.6.0\n\n## Bug Fixes\n- One\n## Improvements\n## Fixes\n- Two"
        #expect(ReleaseChangelogParser.sections(from: notes) == [Section(title: "Bug Fixes", items: ["One", "Two"])])
    }

    @Test("An indented line goes on with its bullet; an indented bullet is one of its own")
    func wrappedBullets() {
        let notes = "## New Features\r\n- A long line\r\n  that goes on\r\n  - A detail\r\n\r\n---\r\n- Last"
        #expect(ReleaseChangelogParser.sections(from: notes) == [
            Section(title: "New Features", items: ["A long line that goes on", "A detail", "Last"]),
        ])
    }

    // MARK: - Areas inside a category (JND-200)

    private typealias Group = ReleaseChangelogSection.Group

    @Test("A bold line, or a smaller heading, names the area of the bullets under it", arguments: [
        "**Spaces & Sidebar**", "**Spaces & Sidebar:**", "**Spaces & Sidebar**:", "** Spaces & Sidebar **  ", "#### Spaces & Sidebar",
    ])
    func areas(heading: String) {
        let notes = "### New Features\n\(heading)\n- One\n- Two\n\n**Files**\n\n- Three\n  goes on\n### Bug Fixes\n\(heading)\n- Four"
        #expect(ReleaseChangelogParser.sections(from: notes) == [
            Section(title: "New Features", groups: [
                Group(area: "Spaces & Sidebar", items: ["One", "Two"]), Group(area: "Files", items: ["Three goes on"]),
            ]),
            Section(title: "Bug Fixes", groups: [Group(area: "Spaces & Sidebar", items: ["Four"])]),
        ])
    }

    @Test("Flat and grouped bullets mix, and the ones without an area come first")
    func flatAndGrouped() {
        let notes = "## New Features\n- Flat\n**Files**\n- One\n## Bug Fixes\n- Flat fix\n## Features\n- Late\n**Alerts**\n- Two\n**Files**\n- Three"
        let sections = ReleaseChangelogParser.sections(from: notes)
        #expect(sections == [
            Section(title: "New Features", groups: [
                Group(items: ["Flat", "Late"]), Group(area: "Files", items: ["One", "Three"]), Group(area: "Alerts", items: ["Two"]),
            ]),
            Section(title: "Bug Fixes", items: ["Flat fix"]),
        ])
        #expect(sections.first?.items == ["Flat", "Late", "One", "Three", "Two"])
        // Late bullets still stand above the area that came before them.
        #expect(ReleaseChangelogParser.sections(from: "## Fixes\n**Files**\n- One\n## Fixes\n- Late").first?.groups.map(\.area) == [nil, "Files"])
    }

    @Test("Text that only looks like an area stays a change, word for word", arguments: [
        "**Files", "Files**", "**Files** and **Alerts**", "**Files** are faster", "***Files***", "** **", "*Files*", "- **Files**", "####Files",
    ])
    func notAnArea(line: String) {
        let text = line.hasPrefix("- ") ? String(line.dropFirst(2)) : line
        #expect(ReleaseChangelogParser.sections(from: "### Bug Fixes\n\(line)\n- One") == [Section(title: "Bug Fixes", items: [text, "One"])])
    }

    @Test("A bold line that goes on with a bullet is part of that bullet")
    func boldContinuation() {
        #expect(ReleaseChangelogParser.sections(from: "## Fixes\n- One\n  **two**\n- Three") == [
            Section(title: "Bug Fixes", items: ["One **two**", "Three"]),
        ])
    }

    @Test("An area without bullets keeps its name on screen, so no text is lost")
    func emptyArea() {
        #expect(ReleaseChangelogParser.sections(from: "**Restart Desk after this update.**") == [
            Section(title: "Changes", groups: [Group(area: "Restart Desk after this update.", items: [])]),
        ])
        #expect(ReleaseChangelogParser.sections(from: "## Fixes\n**Files**\n## Improvements\n- One").first?.groups == [Group(area: "Files", items: [])])
    }

    @Test("Only a heading smaller than New Features, Bug Fixes or Improvements is an area")
    func headingLevels() {
        #expect(ReleaseChangelogParser.sections(from: "# Desk 2\n## Security\n- One\n#### Fixes\n- Two\n#### Keys\n- Three\n##### Files\n- Four") == [
            Section(title: "Security", items: ["One"]), Section(title: "Bug Fixes", items: ["Two"]), Section(title: "Keys", items: ["Three"]),
            Section(title: "Files", items: ["Four"]),
        ])
    }

    // MARK: - Notes without categories

    @Test("Plain notes of older releases become one list named Changes")
    func legacyNotes() {
        let oneLine = "Desk 1.5.3 (43): Restores file links on macOS and iOS, and fixes overlapping text."
        #expect(ReleaseChangelogParser.sections(from: oneLine) == [Section(title: "Changes", items: [oneLine])])
        #expect(ReleaseChangelogParser.sections(from: "First line.\nSecond line.\n\n- A bullet\n#12 is fixed -- *really*") == [
            Section(title: "Changes", items: ["First line.", "Second line.", "A bullet", "#12 is fixed -- *really*"]),
        ])
    }

    @Test("Text above the first category is not lost")
    func introduction() {
        #expect(ReleaseChangelogParser.sections(from: "A big one.\n## Bug Fixes\n- One") == [
            Section(title: "Changes", items: ["A big one."]), Section(title: "Bug Fixes", items: ["One"]),
        ])
    }

    @Test("Empty notes have no categories", arguments: ["", " ", "\n\n", "\r\n\t\n"])
    func emptyNotes(notes: String) {
        #expect(ReleaseChangelogParser.sections(from: notes).isEmpty)
    }

    @Test("Notes with any text in them always show something", arguments: ["## New Features", "---", "-", "##", "# A\n## B", "- \n- "])
    func neverBlank(notes: String) {
        let sections = ReleaseChangelogParser.sections(from: notes)
        #expect(sections.count == 1)
        #expect(sections.allSatisfy { !$0.items.isEmpty && $0.items.allSatisfy { !$0.isEmpty } })
    }

    // MARK: - The changelog

    @Test("One version is cut out of a changelog, with its line breaks")
    func versionSection() {
        let changelog = "# Changelog\nIntro\n\n## 1.6.0\n\n### New Features\n\n- One\n\n## 1.5.10 (2026-12-27)\n- Two\n## 1.5.1\n"
        #expect(ReleaseChangelogParser.notes(forVersion: "1.6.0", inChangelog: changelog) == "### New Features\n\n- One")
        #expect(ReleaseChangelogParser.notes(forVersion: "1.5.10", inChangelog: changelog) == "- Two")
        for missing in ["1.5.1", "1.5", "1.6", "Changelog", ""] {
            #expect(ReleaseChangelogParser.notes(forVersion: missing, inChangelog: changelog) == nil, "\(missing)")
        }
        let entries = ReleaseChangelogParser.entries(inChangelog: changelog)
        #expect(entries.map(\.version) == ["1.6.0", "1.5.10", "1.5.1"])
        #expect(entries.map(\.date) == [nil, "2026-12-27", nil])
    }

    @Test("The apps hold the text of CHANGELOG.md. After an edit: python3 scripts/release_notes.py sync")
    func catalogIsTheChangelog() throws {
        let file = try String(contentsOf: MacSourceGuard.repoRoot.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        #expect(ReleaseChangelogCatalog.markdown == file)
    }

    @Test("The catalog goes back in order, and every version has readable changes")
    func catalog() throws {
        let entries = ReleaseChangelogCatalog.entries
        #expect(entries.map(\.version).prefix(5) == ["1.6.3", "1.6.2", "1.6.1", "1.6.0", "1.5.7"])
        for (newer, older) in zip(entries, entries.dropFirst()) {
            #expect(MacReleaseInfo.compareVersions(newer.version, older.version) == 1, "\(newer.version) above \(older.version)")
        }
        for entry in entries {
            #expect(!entry.sections.isEmpty, "\(entry.version)")
            for section in entry.sections {
                #expect(section.category != .other, "\(entry.version): \(section.title)")
                #expect(!section.groups.isEmpty && section.groups.allSatisfy { !$0.items.isEmpty }, "\(entry.version): \(section.title)")
                #expect(section.items.allSatisfy { $0.count > 10 && !$0.hasPrefix("-") && !$0.contains("#") }, "\(entry.version)")
            }
        }
    }

    @Test("1.6.0 and 1.6.1 group short changes by area; every version before them is a flat list")
    func catalogAreas() throws {
        for entry in ReleaseChangelogCatalog.entries {
            let grouped = MacReleaseInfo.compareVersions(entry.version, "1.6.0") != -1
            for section in entry.sections {
                if grouped {
                    #expect(section.groups.allSatisfy { $0.area != nil }, "\(entry.version): \(section.title)")
                    for item in section.items { #expect(item.split(separator: " ").count <= 10, "\(entry.version): \(item)") }
                } else {
                    #expect(section.groups == [.init(items: section.items)], "\(entry.version): \(section.title)")
                }
            }
        }
        let release = try #require(ReleaseChangelogCatalog.entries.first { $0.version == "1.6.0" })
        #expect(release.sections.map(\.category) == [.newFeatures, .bugFixes, .improvements])
        #expect(release.sections.map { $0.groups.map(\.area) } == [
            ["Spaces & Sidebar", "Agenda & Approvals", "Files & Previews", "Alerts & Widgets", "Voice, Memory & Settings"],
            ["Feed & Previews", "Agenda & Approvals", "Voice, Memory & Security"],
            ["Feed & Tables", "Alerts & Updates"],
        ])
        #expect(release.sections.map(\.items.count) == [15, 7, 4])
    }

    @Test("The full changelog also shows the update on offer, in its place")
    func incomingRelease() {
        let known = ReleaseChangelogCatalog.entries
        let newer = ReleaseChangelogCatalog.entries(including: Self.release("99.0", notes: "## Bug Fixes\n- One"))
        #expect(newer.first == ReleaseChangelogEntry(version: "99.0", sections: [Section(title: "Bug Fixes", items: ["One"])]))
        #expect(Array(newer.dropFirst()) == known)
        #expect(ReleaseChangelogCatalog.entries(including: Self.release("1.5.6.1", notes: "One")).map(\.version).prefix(6) == ["1.6.3", "1.6.2", "1.6.1", "1.6.0", "1.5.7", "1.5.6.1"])
        #expect(ReleaseChangelogCatalog.entries(including: Self.release("1.6", notes: "Other words")) == known)
        #expect(ReleaseChangelogCatalog.entries(including: Self.release("99.0", notes: " ")) == known)
        #expect(ReleaseChangelogCatalog.entries(including: nil) == known)
    }

    private static func release(_ version: String, notes: String) -> MacReleaseInfo {
        MacReleaseInfo(
            version: version, build: 99, bundleId: MacReleaseInfo.expectedBundleId, minOsVersion: "15.0", arch: ["arm64", "x86_64"],
            filename: "Desk-macOS-universal.zip", sha256: String(repeating: "a", count: 64), sizeBytes: 1, publishedAt: "", notes: notes
        )
    }
}

#if os(macOS)
/// The release scripts, run for real in a folder of their own with a key made for the test.
@Suite("Release notes scripts")
struct ReleaseNotesScriptTests {
    private struct Output { let status: Int32, text: String, errors: String }

    private static func run(_ arguments: [String], environment: [String: String] = [:]) throws -> Output {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // Both outputs are far smaller than a pipe holds, so reading one after the other cannot block.
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errors = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return Output(status: process.terminationStatus, text: text, errors: errors)
    }

    private static func script(_ name: String) -> String { MacSourceGuard.repoRoot.appendingPathComponent("scripts/\(name)").path }

    private static func inTemporaryFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("release-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    /// Without Python's `cryptography`, the scripts sign with OpenSSL. The LibreSSL of macOS cannot sign Ed25519.
    private static let canSign = (try? run(["openssl", "version"]).text.hasPrefix("OpenSSL")) == true

    @Test("The script and the app read the same notes for every version")
    func scriptMatchesParser() throws {
        for version in ReleaseChangelogCatalog.entries.map(\.version) {
            let output = try Self.run(["python3", Self.script("release_notes.py"), "notes", "--version", version])
            #expect(output.status == 0, "\(output.errors)")
            #expect(output.text == ReleaseChangelogParser.notes(forVersion: version, inChangelog: ReleaseChangelogCatalog.markdown).map { $0 + "\n" })
        }
        let missing = try Self.run(["python3", Self.script("release_notes.py"), "notes", "--version", "0.0.1"])
        #expect(missing.status != 0)
        #expect(missing.text.isEmpty)
    }

    @Test("Sync writes the very file that the apps hold")
    func syncedCopy() throws {
        try Self.inTemporaryFolder { folder in
            let copy = "Packages/DeskCore/Sources/DeskCore/Models/ReleaseChangelogText.swift"
            for path in ["scripts/release_notes.py", "CHANGELOG.md"] {
                let target = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: MacSourceGuard.repoRoot.appendingPathComponent(path), to: target)
            }
            let written = folder.appendingPathComponent(copy)
            try FileManager.default.createDirectory(at: written.deletingLastPathComponent(), withIntermediateDirectories: true)
            let output = try Self.run(["python3", folder.appendingPathComponent("scripts/release_notes.py").path, "sync"])
            #expect(output.status == 0, "\(output.errors)")
            let committed = MacSourceGuard.repoRoot.appendingPathComponent(copy)
            #expect(try String(contentsOf: written, encoding: .utf8) == String(contentsOf: committed, encoding: .utf8))
        }
    }

    @Test("Staging signs a manifest that verifies and holds the notes line for line", .enabled(if: canSign))
    func stagedNotes() throws {
        let changelogNotes = try #require(ReleaseChangelogParser.notes(forVersion: "1.6.0", inChangelog: ReleaseChangelogCatalog.markdown))
        let own = "## New Features\n\n- One \"quoted\" $HOME `line`\n  that goes on\n\n## Bug Fixes\n\n- Two: äé"

        #expect(try Self.stage([]) == changelogNotes)
        #expect(try Self.stage([], built: "From the build") == "From the build")
        #expect(try Self.stage(["--notes", "Short"], built: "From the build") == "Short")
        #expect(try Self.stage(["--notes", ""], built: "From the build") == "")
        #expect(try Self.stage([], version: "0.0.1") == "")
        #expect(try Self.stage(["--notes-file", "FILE"], file: own + "\n", built: "From the build") == own)
        #expect(try Self.stage(["--notes-file", "FILE"], file: "# Log\n## 1.6.0\n\(own)\n## 1.5.7\n- Old") == own)
        // Notes that are missing or meant for another version stop the release.
        #expect(try Self.stage(["--notes-file", "FILE"], file: "## 1.5.7\n- Old") == nil)
        #expect(try Self.stage(["--notes-file", "FILE"], file: " \n") == nil)
        #expect(try Self.stage(["--notes-file", "/nowhere/notes.md"]) == nil)
        #expect(try Self.stage(["--notes-file", "FILE", "--notes", "Short"], file: own) == nil)
    }

    /// The notes in the staged manifest once its signature has been checked, or nil when the script refused.
    private static func stage(_ arguments: [String], version: String = "1.6.0", file: String? = nil, built: String = "") throws -> String? {
        var notes: String?
        try inTemporaryFolder { folder in
            let key = Curve25519.Signing.PrivateKey(), publicKey = key.publicKey.rawRepresentation
            // PKCS#8 for Ed25519 is this fixed start and the 32 bytes of the key.
            let der = Data([0x30, 0x2E, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]) + key.rawRepresentation
            let pem = folder.appendingPathComponent("test.key")
            try "-----BEGIN PRIVATE KEY-----\n\(der.base64EncodedString())\n-----END PRIVATE KEY-----\n".write(to: pem, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pem.path)

            let archive = Data("not a real archive".utf8), bundleId = MacReleaseInfo.expectedBundleId
            try archive.write(to: folder.appendingPathComponent("Desk-macOS-universal.zip"))
            let manifest: [String: Any] = [
                "version": version, "build": 48, "bundleId": bundleId, "minOsVersion": "15.0", "arch": ["arm64", "x86_64"],
                "filename": "Desk-macOS-universal.zip", "downloadPath": "/api/releases/mac/download", "sizeBytes": archive.count,
                "sha256": SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined(),
                "publishedAt": "2026-12-29T00:00:00Z", "notes": built,
            ]
            try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("latest.json"))
            let notesFile = folder.appendingPathComponent("notes.md")
            try file?.write(to: notesFile, atomically: true, encoding: .utf8)

            let staged = folder.appendingPathComponent("staged")
            let output = try run(
                ["bash", script("stage-mac-release.sh"), "--src-dir", folder.path, "--dest-dir", staged.path, "--signing-key", pem.path]
                    + arguments.map { $0 == "FILE" ? notesFile.path : $0 },
                environment: ["DESK_MAC_BUNDLE_ID": bundleId]
            )
            let result = staged.appendingPathComponent("latest.json")
            guard output.status == 0 else {
                #expect(!FileManager.default.fileExists(atPath: result.path), "a refused release must stage nothing")
                return
            }
            let release = try JSONDecoder().decode(MacReleaseInfo.self, from: Data(contentsOf: result))
            let keyId = "ed25519-" + SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined().prefix(16)
            try MacReleaseManifestVerifier.verify(release: release, trustedPublicKeysById: [keyId: publicKey.base64EncodedString()])
            notes = release.notes
        }
        return notes
    }
}
#endif
