import Foundation
import Testing
@testable import DeskCore

/// Builds the first bytes of program files, as `<mach-o/loader.h>` and `<mach-o/fat.h>` lay them out.
private enum MachOFixture {
    static let arm64: (UInt32, UInt32) = (0x0100_000C, 0)
    static let arm64e: (UInt32, UInt32) = (0x0100_000C, 0x8000_0002)
    static let x86_64: (UInt32, UInt32) = (0x0100_0007, 3)
    static let x86_64h: (UInt32, UInt32) = (0x0100_0007, 8)
    static let i386: (UInt32, UInt32) = (7, 3)

    static func words(_ values: [UInt32], bigEndian: Bool) -> Data {
        values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: bigEndian ? value.bigEndian : value.littleEndian) { data.append(contentsOf: $0) }
        }
    }

    /// `body` bytes of load commands follow the header.
    static func thin(_ cpu: (UInt32, UInt32), body: Int = 16, bigEndian: Bool = false, is64: Bool = true) -> Data {
        var header = [is64 ? 0xFEED_FACF : 0xFEED_FACE, cpu.0, cpu.1, 2, 1, UInt32(body), 0]
        if is64 { header.append(0) }
        return words(header, bigEndian: bigEndian) + Data(count: body)
    }

    static func fat(_ slices: [((UInt32, UInt32), Data)], bigEndian: Bool = true, is64: Bool = false) -> Data {
        var table: [UInt32] = [is64 ? 0xCAFE_BABF : 0xCAFE_BABE, UInt32(slices.count)]
        var offset = 8 + slices.count * (is64 ? 32 : 20)
        var bodies = Data()
        for (cpu, data) in slices {
            func wide(_ value: Int) -> [UInt32] { bigEndian ? [0, UInt32(value)] : [UInt32(value), 0] }
            table += [cpu.0, cpu.1]
            table += is64 ? wide(offset) + wide(data.count) + [0, 0] : [UInt32(offset), UInt32(data.count), 0]
            bodies += data
            offset += data.count
        }
        return words(table, bigEndian: bigEndian) + bodies
    }

    static let universal = fat([(x86_64, thin(x86_64)), (arm64, thin(arm64))])
}

private func architectures(_ data: Data) throws -> Set<MacCPUArchitecture> {
    try MachOArchitectureReader.architectures(in: data)
}

@Suite("Mach-O architecture reader (JND-203)")
struct MachOArchitectureReaderTests {
    @Test("A thin file names its one processor, in either byte order")
    func thin() throws {
        for bigEndian in [false, true] {
            #expect(try architectures(MachOFixture.thin(MachOFixture.arm64, bigEndian: bigEndian)) == [.arm64])
            #expect(try architectures(MachOFixture.thin(MachOFixture.x86_64, bigEndian: bigEndian)) == [.x86_64])
        }
    }

    @Test("A universal file names every slice, with 32-bit and 64-bit offsets, in either byte order")
    func universal() throws {
        let slices = [(MachOFixture.x86_64, MachOFixture.thin(MachOFixture.x86_64)), (MachOFixture.arm64, MachOFixture.thin(MachOFixture.arm64))]
        for bigEndian in [false, true] {
            for is64 in [false, true] {
                #expect(try architectures(MachOFixture.fat(slices, bigEndian: bigEndian, is64: is64)) == [.arm64, .x86_64])
            }
        }
        #expect(try architectures(MachOFixture.fat([slices[1]])) == [.arm64])
    }

    @Test("Variants that not every Mac runs, and 32-bit programs, do not count")
    func variants() throws {
        #expect(try architectures(MachOFixture.thin(MachOFixture.arm64e)).isEmpty)
        #expect(try architectures(MachOFixture.thin(MachOFixture.x86_64h)).isEmpty)
        #expect(try architectures(MachOFixture.thin(MachOFixture.i386, is64: false)).isEmpty)
        let mixed = MachOFixture.fat([
            (MachOFixture.arm64, MachOFixture.thin(MachOFixture.arm64)), (MachOFixture.arm64e, MachOFixture.thin(MachOFixture.arm64e)),
        ])
        #expect(try architectures(mixed) == [.arm64])
    }

    @Test("A file cut off at any byte never passes")
    func truncated() {
        for whole in [MachOFixture.thin(MachOFixture.arm64), MachOFixture.universal] {
            for length in 0..<whole.count {
                #expect(throws: MachOReadError.self, "\(length) of \(whole.count) bytes") { try architectures(whole.prefix(length)) }
            }
        }
    }

    @Test("Files that are no program are refused as such")
    func notMachO() {
        let javaClass = MachOFixture.words([0xCAFE_BABE, 65], bigEndian: true) + Data(count: 4000)
        for data in [Data("#!/bin/sh\necho hello, this is a script\n".utf8), Data(count: 64), javaClass] {
            #expect(throws: MachOReadError.notMachO) { try architectures(data) }
        }
    }

    @Test("A slice table that does not match the slices is refused")
    func corrupt() {
        let thinARM = MachOFixture.thin(MachOFixture.arm64)
        let corrupt = [
            MachOFixture.fat([]),
            MachOFixture.fat([(MachOFixture.x86_64, thinARM)]),
            MachOFixture.fat([(MachOFixture.arm64, Data(count: 64))]),
            MachOFixture.fat([(MachOFixture.arm64, thinARM), (MachOFixture.arm64, thinARM)]),
            // The slice starts inside the table.
            MachOFixture.words([0xCAFE_BABE, 1, MachOFixture.arm64.0, 0, 8, 40, 0], bigEndian: true) + thinARM,
        ]
        for data in corrupt {
            #expect { try architectures(data) } throws: { if case .malformed = $0 as? MachOReadError { true } else { false } }
        }
        // Offset and size near the largest number must not overflow.
        let huge = MachOFixture.words(
            [0xCAFE_BABF, 1, MachOFixture.arm64.0, 0, .max, .max, .max, .max, 0, 0], bigEndian: true
        ) + thinARM
        #expect(throws: MachOReadError.truncated) { try architectures(huge) }
        // Half a program inside a whole file.
        #expect(throws: MachOReadError.self) {
            try architectures(MachOFixture.fat([(MachOFixture.arm64, thinARM.prefix(20)), (MachOFixture.x86_64, MachOFixture.thin(MachOFixture.x86_64))]))
        }
    }

    @Test("It agrees with a real program of this Mac, read from disk")
    func realFile() throws {
        let found = try MachOArchitectureReader.architectures(ofFileAt: URL(fileURLWithPath: "/usr/bin/codesign"))
        // System programs are arm64e on Apple silicon, so only the Intel slice is certain.
        #expect(found.isSubset(of: [.arm64, .x86_64]))
        let tests = try #require(Bundle.main.executableURL)
        #expect(try !MachOArchitectureReader.architectures(ofFileAt: tests).isEmpty || found.contains(.x86_64))
    }
}

@Suite("Silicon hub, Intel remote (JND-203)")
struct DeskBackendArchitectureTests {
    /// A `Contents` folder with the program `MacOS/Desk` and the given helpers.
    private func withBundle(app: Data, helpers: [String: Data]? = nil, _ body: (URL, URL) throws -> Void) throws {
        let contents = FileManager.default.temporaryDirectory.appendingPathComponent("desk-arch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: contents) }
        let executable = contents.appendingPathComponent("MacOS/Desk")
        var files = [executable: app]
        for (name, data) in helpers ?? [:] { files[contents.appendingPathComponent("Helpers/\(name)")] = data }
        for (url, data) in files {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try body(contents, executable)
    }

    private func validate(app: Data, helpers: [String: Data]? = nil, host: MacCPUArchitecture) throws {
        try withBundle(app: app, helpers: helpers) {
            try DeskBackendArchitecture.validateUpdate(contentsFolder: $0, executable: $1, host: host)
        }
    }

    @Test("Apple silicon is the hub and Intel the remote")
    func roles() {
        #expect(DeskBackendArchitecture.helperArchitecture == .arm64)
        #expect(DeskBackendArchitecture.role(of: .arm64) == .hub)
        #expect(DeskBackendArchitecture.role(of: .x86_64) == .remoteClient)
    }

    @Test("A release without helpers passes on both, as every release so far")
    func noHelpers() throws {
        for host in MacCPUArchitecture.allCases { try validate(app: MachOFixture.universal, host: host) }
    }

    @Test("Apple silicon helpers pass on both: Intel never asks for Intel helpers")
    func siliconHelpers() throws {
        let helpers = ["node": MachOFixture.thin(MachOFixture.arm64), "herdr/herdr": MachOFixture.thin(MachOFixture.arm64), "server.js": Data("console.log(1)".utf8)]
        for host in MacCPUArchitecture.allCases { try validate(app: MachOFixture.universal, helpers: helpers, host: host) }
    }

    @Test("An Intel Mac does not even open the helpers")
    func intelIgnoresHelpers() throws {
        let cutOff = MachOFixture.thin(MachOFixture.arm64).prefix(10)
        try validate(app: MachOFixture.universal, helpers: ["node": cutOff], host: .x86_64)
        #expect(throws: MachOReadError.self) { try validate(app: MachOFixture.universal, helpers: ["node": cutOff], host: .arm64) }
    }

    @Test("A hub refuses a helper it cannot run")
    func wrongHelper() {
        #expect(throws: DeskUpdateArchitectureError.helperCannotRun("herdr")) {
            try validate(app: MachOFixture.universal, helpers: ["bin/herdr": MachOFixture.thin(MachOFixture.x86_64)], host: .arm64)
        }
    }

    @Test("The app itself must run on this Mac, and an unreadable one is refused")
    func appSlice() {
        let onlyARM = MachOFixture.thin(MachOFixture.arm64)
        #expect(throws: DeskUpdateArchitectureError.appCannotRun(.x86_64)) { try validate(app: onlyARM, host: .x86_64) }
        #expect(throws: DeskUpdateArchitectureError.appCannotRun(.arm64)) { try validate(app: MachOFixture.thin(MachOFixture.x86_64), host: .arm64) }
        #expect(throws: MachOReadError.notMachO) { try validate(app: Data("not a program".utf8), host: .arm64) }
    }

    @Test("The updater starts no lipo")
    func noLipo() throws {
        let source = try MacSourceGuard.strippedSource("DeskMacApp/Services/MacUpdateManager.swift")
        #expect(!source.contains("lipo"))
        #expect(source.contains("DeskBackendArchitecture.validateUpdate("))
    }
}
