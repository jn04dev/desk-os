import Foundation
import Testing
@testable import DeskCore

@Suite("The mode in config.json (JND-207)")
struct BackendModeConfigTests {
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test("It reads the mode, and tells none from a wrong one")
    func read() throws {
        #expect(try BackendModeConfig.mode(in: Data(#"{"backendMode":"embedded"}"#.utf8)) == .embedded)
        #expect(try BackendModeConfig.mode(in: Data(#"{"tailnet":{"backendMode":"embedded"}}"#.utf8)) == nil)
        for wrong in [#"{"backendMode":"cloud"}"#, #"{"backendMode":null}"#, #"{"backendMode":1}"#] {
            #expect(throws: BackendModeConfigError.unknownMode) { try BackendModeConfig.mode(in: Data(wrong.utf8)) }
        }
        for broken in ["", "[]", "{", "{\"a\":1,}x"] {
            #expect(throws: (any Error).self) { try BackendModeConfig.mode(in: Data(broken.utf8)) }
        }
    }

    @Test("It adds one line and leaves every other byte alone")
    func add() throws {
        let original = "  {\n\t\"userName\": \"Zoë {x}\",   \"tailnet\": { \"port\": 8766.0 },\n\"big\": 12345678901234567890 }\n\n"
        let result = text(try BackendModeConfig.adding(.external, to: Data(original.utf8)))
        #expect(result.replacingOccurrences(of: "\n  \"backendMode\": \"external\",", with: "") == original)
        #expect(try BackendModeConfig.mode(in: Data(result.utf8)) == .external)
        for empty in ["{}", "{ }\n"] {
            #expect(try BackendModeConfig.mode(in: BackendModeConfig.adding(.embedded, to: Data(empty.utf8))) == .embedded)
        }
        #expect(try BackendModeConfig.mode(in: BackendModeConfig.newFile(mode: .embedded)) == .embedded)
    }

    @Test("It never changes a mode that is there")
    func never() {
        #expect(throws: BackendModeConfigError.alreadySet) {
            try BackendModeConfig.adding(.embedded, to: Data(#"{"backendMode":"external"}"#.utf8))
        }
        #expect(throws: (any Error).self) { try BackendModeConfig.adding(.embedded, to: Data("[{}]".utf8)) }
    }
}

@Suite("Helpers of an update (JND-207)")
struct BackendBundleTests {
    private static let arm = MachOFixture.thin(MachOFixture.arm64, body: 64)

    /// A Desk.app with a backend, which each test then breaks in one way.
    private final class App {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("desk-bundle-\(UUID().uuidString)/Desk.app")
        var contents: URL { url.appendingPathComponent("Contents") }
        deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        static let parts = [BackendBundle.nodePath, BackendBundle.herdrPath, BackendBundle.serverPath]

        init(node: Data = BackendBundleTests.arm, herdr: Data = BackendBundleTests.arm) throws {
            try put(BackendBundle.nodePath, node)
            try put(BackendBundle.herdrPath, herdr)
            try put(BackendBundle.serverPath, Data("console.log(1)".utf8))
            try list(Self.parts)
        }

        func link(_ path: String, to destination: String) throws {
            try FileManager.default.createSymbolicLink(
                atPath: contents.appendingPathComponent(path).path, withDestinationPath: destination
            )
        }

        func put(_ path: String, _ data: Data) throws {
            let place = contents.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: place)
        }

        func remove(_ path: String) throws { try FileManager.default.removeItem(at: contents.appendingPathComponent(path)) }

        /// Writes the list as the build script does.
        func list(_ paths: [String], schema: Int = 1) throws {
            let files = try paths.map { path in
                let place = contents.appendingPathComponent(path)
                let sum = FileManager.default.fileExists(atPath: place.path) ? try BackendBundle.sha256(of: place) : ""
                return ["path": path, "kind": path.hasPrefix("Helpers/") ? "helper" : "data", "sha256": sum]
            }
            let json: [String: Any] = [
                "schema": schema, "build": "b1", "nodeVersion": "24.24.0", "herdrVersion": "0.9.5", "serverCommit": "abc", "files": files,
            ]
            try put(BackendBundle.manifestPath, JSONSerialization.data(withJSONObject: json))
        }

        func validate(
            host: MacCPUArchitecture = .arm64, isRequired: Bool = true, signer: (URL) throws -> CodeSigner = { _ in .adHoc }
        ) throws {
            try BackendBundle.validateUpdate(app: url, host: host, isRequired: isRequired, signer: signer)
        }
    }

    @Test("Good Apple silicon helpers pass, with no Intel helper asked for")
    func valid() throws {
        let app = try App()
        for host in MacCPUArchitecture.allCases { try app.validate(host: host) }
        #expect(try BackendBundle.manifest(contentsFolder: app.contents)?.build == "b1")
    }

    @Test("A helper for the wrong processor is refused, though its checksum is right")
    func wrongProcessor() throws {
        let app = try App(node: MachOFixture.thin(MachOFixture.x86_64, body: 64))
        #expect(throws: DeskUpdateArchitectureError.helperCannotRun("node")) { try app.validate() }
        let herdr = try App(herdr: MachOFixture.thin(MachOFixture.x86_64, body: 64))
        #expect(throws: DeskUpdateArchitectureError.helperCannotRun("herdr")) { try herdr.validate() }
    }

    @Test("A missing helper is refused")
    func missing() throws {
        let app = try App()
        try app.remove("Helpers/node")
        #expect(throws: BackendBundleError.missing("node")) { try app.validate() }
        let noHerdr = try App()
        try noHerdr.remove(BackendBundle.herdrPath)
        #expect(throws: BackendBundleError.missing("herdr")) { try noHerdr.validate() }
        let noServer = try App()
        try noServer.remove("Resources/desk-server/server.mjs")
        #expect(throws: BackendBundleError.missing("server.mjs")) { try noServer.validate() }
    }

    @Test("A damaged helper is refused: one bit, a cut, no program, or a link")
    func damaged() throws {
        var flipped = Self.arm
        flipped[flipped.count - 1] ^= 1
        for bad in [flipped, Self.arm.dropLast(8), Self.arm.prefix(10), Data("#!/bin/sh\n".utf8), Data()] {
            let app = try App()
            try app.put("Helpers/node", Data(bad))
            #expect(throws: BackendBundleError.damaged("node")) { try app.validate() }
        }
        let script = try App()
        try script.put("Resources/desk-server/server.mjs", Data("console.log(2)".utf8))
        #expect(throws: BackendBundleError.damaged("server.mjs")) { try script.validate() }
        let link = try App()
        try link.put("Resources/node", Self.arm)
        try link.remove("Helpers/node")
        try link.link("Helpers/node", to: "../Resources/node")
        #expect(throws: BackendBundleError.damaged("node")) { try link.validate() }
    }

    @Test("A helper that the list does not name is refused")
    func unexpected() throws {
        let app = try App()
        try app.put("Helpers/tools/extra", Self.arm)
        #expect(throws: BackendBundleError.unexpected("extra")) { try app.validate() }
    }

    @Test("A link among the helpers is refused, wherever it leads", arguments: ["node", "../Resources", "/usr/bin/true", "nowhere"])
    func links(destination: String) throws {
        for place in ["Helpers/tool", "Helpers/tools/tool"] {
            let app = try App()
            try FileManager.default.createDirectory(at: app.contents.appendingPathComponent("Helpers/tools"), withIntermediateDirectories: true)
            try app.link(place, to: destination)
            #expect(throws: BackendBundleError.unexpected("tool"), "\(place)") { try app.validate() }
            try app.validate(host: .x86_64)
        }
    }

    @Test("A helpers folder that is a link is refused, also in an app without a backend")
    func linkedFolder() throws {
        let app = try App()
        let helpers = app.contents.appendingPathComponent("Helpers")
        try FileManager.default.moveItem(at: helpers, to: app.contents.appendingPathComponent("Other"))
        try app.link("Helpers", to: "Other")
        #expect(throws: BackendBundleError.unexpected("Helpers")) { try app.validate() }

        let none = try App()
        for path in App.parts + [BackendBundle.manifestPath] { try none.remove(path) }
        try none.link("Helpers/tool", to: "/usr/bin/true")
        #expect(throws: BackendBundleError.unexpected("tool")) { try none.validate(isRequired: false) }
    }

    @Test("A list that is absent, broken, of a later form, or points out of the app is refused")
    func badList() throws {
        let absent = try App()
        try absent.remove(BackendBundle.manifestPath)
        #expect(throws: BackendBundleError.manifestInvalid) { try absent.validate() }
        let broken = try App()
        try broken.put(BackendBundle.manifestPath, Data("{".utf8))
        #expect(throws: BackendBundleError.manifestInvalid) { try broken.validate() }
        let later = try App()
        try later.list(App.parts, schema: 2)
        #expect(throws: BackendBundleError.manifestInvalid) { try later.validate() }
        for path in ["../outside", "Resources/../../x", "Resources//x", "/etc/hosts"] {
            let app = try App()
            try app.list(App.parts + [path])
            #expect(throws: BackendBundleError.manifestInvalid, "\(path)") { try app.validate() }
        }
        for absent in App.parts {
            let app = try App()
            try app.list(App.parts.filter { $0 != absent })
            #expect(throws: BackendBundleError.manifestInvalid, "\(absent)") { try app.validate() }
        }
    }

    @Test("An update without a backend passes only on a Desk that has none")
    func noBackend() throws {
        let app = try App()
        for path in App.parts + [BackendBundle.manifestPath] { try app.remove(path) }
        try app.validate(isRequired: false)
        #expect(throws: BackendBundleError.missing("backend")) { try app.validate(isRequired: true) }
        try app.validate(host: .x86_64, isRequired: true)
    }

    @Test("Helpers must have the signer of Desk")
    func signers() throws {
        let app = try App()
        func signers(app appSigner: CodeSigner, node: CodeSigner) -> (URL) throws -> CodeSigner {
            { $0.lastPathComponent == "node" ? node : appSigner }
        }
        for same in [CodeSigner.adHoc, .team("ABCDE12345"), .certificate("ff")] {
            try app.validate(signer: signers(app: same, node: same))
        }
        // Node as its makers signed it, or not signed again.
        for (one, other) in [(CodeSigner.team("ABCDE12345"), CodeSigner.team("HX7739G8FX")), (.team("ABCDE12345"), .adHoc), (.adHoc, .team("HX7739G8FX"))] {
            #expect(throws: BackendBundleError.otherSigner("node")) { try app.validate(signer: signers(app: one, node: other)) }
        }
        #expect(throws: BackendBundleError.otherSigner("herdr")) {
            try app.validate { $0.lastPathComponent == "herdr" ? .adHoc : .team("ABCDE12345") }
        }
        struct Invalid: Error {}
        #expect(throws: Invalid.self) { try app.validate { _ in throw Invalid() } }
    }

    @Test("An Intel Mac looks at none of it")
    func intel() throws {
        let app = try App(node: Data("garbage".utf8))
        try app.put("Helpers/extra", Data())
        try app.validate(host: .x86_64) { _ in Issue.record("asked for a signer"); return .adHoc }
    }
}

@Suite("Rights and pins of the backend build (JND-207)")
struct BackendBuildFilesTests {
    private func read(_ path: String) throws -> Data {
        try Data(contentsOf: MacSourceGuard.repoRoot.appendingPathComponent(path))
    }

    @Test("Node gets the right to compile at run time, and nothing else")
    func entitlements() throws {
        let plist = try PropertyListSerialization.propertyList(from: read("Config/NodeHelper.entitlements"), format: nil) as? [String: Any]
        #expect(plist?.keys.sorted() == ["com.apple.security.cs.allow-jit"])
        #expect(plist?["com.apple.security.cs.allow-jit"] as? Bool == true)
        let app = String(decoding: try read("DeskMacApp/DeskMac.entitlements"), as: UTF8.self)
        for never in ["allow-dyld-environment-variables", "get-task-allow", "disable-library-validation"] { #expect(!app.contains(never)) }
    }

    @Test("Herdr is pinned to the Apple silicon program of one release, and the licence texts are of that version")
    func herdr() throws {
        let pins = try #require(JSONSerialization.jsonObject(with: read("Config/backend-pins.json")) as? [String: [String: String]])
        let herdr = try #require(pins["herdr"])
        let version = try #require(herdr["version"])
        #expect(version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil)
        #expect(herdr["url"] == "https://github.com/herdrdev/herdr/releases/download/v\(version)/herdr-macos-aarch64")
        #expect(herdr["sha256"]?.wholeMatch(of: /[0-9a-f]{64}/) != nil)
        let licenses = String(decoding: try read("Config/licenses/herdr.txt"), as: UTF8.self)
        #expect(licenses.hasPrefix("Desk contains Herdr \(version), https://github.com/herdrdev/herdr,"))
        for part in ["Apache License", "MIT License", "ghostty", "simdutf", "highway"] {
            #expect(licenses.localizedCaseInsensitiveContains(part), "\(part)")
        }
    }

    @Test("Node and Desk Server are pinned exactly, for Apple silicon only")
    func pins() throws {
        let pins = try #require(JSONSerialization.jsonObject(with: read("Config/backend-pins.json")) as? [String: [String: String]])
        let node = try #require(pins["node"])
        let version = try #require(node["version"])
        #expect(version.wholeMatch(of: /24\.\d+\.\d+/) != nil)
        #expect(node["url"] == "https://nodejs.org/dist/v\(version)/node-v\(version)-darwin-arm64.tar.gz")
        #expect(node["sha256"]?.wholeMatch(of: /[0-9a-f]{64}/) != nil)
        #expect(pins["server"]?["commit"]?.wholeMatch(of: /[0-9a-f]{40}/) != nil)
    }

    @Test("The updater checks the helpers and their signer")
    func updater() throws {
        let source = try MacSourceGuard.strippedSource("DeskMacApp/Services/MacUpdateManager.swift")
        #expect(source.contains("BackendBundle.validateUpdate(") && source.contains("MacCodeSignature.signer(of:"))
    }

    @Test("Nothing in the Mac app ends a process by its name")
    func byNumberOnly() throws {
        for file in try MacSourceGuard.swiftFiles(under: "DeskMacApp") {
            let source = try MacSourceGuard.strippedSource(file)
            for word in ["pkill", "killall", "NSRunningApplication.runningApplications"] { #expect(!source.contains(word), "\(file)") }
        }
    }
}
