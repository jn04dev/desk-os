import Foundation
import Testing
@testable import DeskCore

private struct Folder {
    let dir: URL
    var config: URL { dir.appendingPathComponent("userConfigs.json") }

    init(_ contents: String? = nil) throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("krisp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let contents { try Data(contents.utf8).write(to: config) }
    }

    var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    func json() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
    }

    func text() throws -> String { try String(contentsOf: config, encoding: .utf8) }

    func remove() { try? FileManager.default.removeItem(at: dir) }
}

private let desk = KrispGuardHelper.deskProcessNames

@Suite("KrispGuardHelper")
struct KrispGuardHelperTests {
    @Test("Recognises a Krisp input device by name")
    func deviceName() {
        #expect(KrispGuardHelper.isKrispDevice("Krisp Microphone"))
        #expect(KrispGuardHelper.isKrispDevice("KRISP"))
        #expect(!KrispGuardHelper.isKrispDevice("MacBook Pro Microphone"))
        #expect(!KrispGuardHelper.isKrispDevice(""))
    }

    @Test("Without Krisp there is nothing to show and nothing is created")
    func notInstalled() throws {
        let folder = try Folder()
        defer { folder.remove() }
        #expect(KrispGuardHelper.status(at: folder.config) == .notInstalled)
        #expect(throws: KrispGuardHelper.GuardError.notInstalled) {
            try KrispGuardHelper.excludeDesk(at: folder.config)
        }
        #expect(folder.files.isEmpty)
    }

    @Test("Adds the missing names, keeps every other key, and backs the original up first")
    func merges() throws {
        let original = #"{"BLOCKED_USER_APPS":["zoom.us","node"],"flag":true,"count":3,"gain":0.5,"nested":{"path":"/a/b","list":[1,null]}}"#
        let folder = try Folder(original)
        defer { folder.remove() }
        let added = desk.filter { $0 != "node" }
        #expect(KrispGuardHelper.status(at: folder.config) == .needsExclusion(missing: added))

        let backup = try #require(try KrispGuardHelper.excludeDesk(at: folder.config))

        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        let merged = try folder.json()
        #expect(merged["BLOCKED_USER_APPS"] as? [String] == ["zoom.us", "node"] + added)
        var others = merged
        others["BLOCKED_USER_APPS"] = nil
        var before = try #require(JSONSerialization.jsonObject(with: Data(original.utf8)) as? [String: Any])
        before["BLOCKED_USER_APPS"] = nil
        #expect(NSDictionary(dictionary: others).isEqual(to: before))
        #expect(try folder.text().contains("\"flag\" : true"))
        #expect(KrispGuardHelper.status(at: folder.config) == .excluded)
    }

    @Test("A second run changes nothing and makes no backup")
    func idempotent() throws {
        let folder = try Folder("{}")
        defer { folder.remove() }
        try KrispGuardHelper.excludeDesk(at: folder.config)
        let text = try folder.text()
        let files = folder.files

        #expect(try KrispGuardHelper.excludeDesk(at: folder.config) == nil)
        #expect(try folder.text() == text)
        #expect(folder.files == files)
        #expect(try folder.json()["BLOCKED_USER_APPS"] as? [String] == desk)
    }

    @Test("Keeps the file's permissions")
    func permissions() throws {
        let folder = try Folder("{}")
        defer { folder.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.config.path)
        let backup = try #require(try KrispGuardHelper.excludeDesk(at: folder.config))
        for url in [folder.config, backup] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test(
        "Leaves a damaged or unfamiliar file exactly as it was",
        arguments: [
            "{\"BLOCKED_USER_APPS\":[\"zoom\"",
            "",
            "[\"zoom\"]",
            #"{"BLOCKED_USER_APPS":"zoom"}"#,
            #"{"BLOCKED_USER_APPS":[1,2]}"#,
            #"{"BLOCKED_USER_APPS":null}"#,
            #"{"settings":{"BLOCKED_USER_APPS":["zoom"]}}"#,
        ]
    )
    func refuses(contents: String) throws {
        let folder = try Folder(contents)
        defer { folder.remove() }
        #expect(KrispGuardHelper.status(at: folder.config) == .unreadable)
        #expect(throws: KrispGuardHelper.GuardError.unexpectedFormat) {
            try KrispGuardHelper.excludeDesk(at: folder.config)
        }
        #expect(try folder.text() == contents)
        #expect(folder.files == ["userConfigs.json"])
    }
}
