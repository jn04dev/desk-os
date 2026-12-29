import Foundation

/// The processor types Desk ships for.
public enum MacCPUArchitecture: String, Sendable, CaseIterable, Hashable {
    /// Apple silicon.
    case arm64
    /// Intel.
    case x86_64
}

public enum MachOReadError: Error, LocalizedError, Equatable, Sendable {
    case notMachO
    case truncated
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .notMachO: return "The file is not a Mach-O program."
        case .truncated: return "The Mach-O file ends too early."
        case .malformed(let detail): return "The Mach-O header is not valid: \(detail)"
        }
    }
}

/// Reads which processors a program file is built for, straight from its header (JND-203).
///
/// This replaces `/usr/bin/lipo`, which on a Mac without Apple's Command Line Tools is only a stub that asks
/// to install them. Like `lipo -archs`, it counts plain `arm64` and `x86_64` only: a slice for a variant that
/// not every Mac runs (`arm64e`, `x86_64h`) and a 32-bit slice are valid, but give no architecture.
public enum MachOArchitectureReader {
    public static func architectures(ofFileAt url: URL) throws -> Set<MacCPUArchitecture> {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        return try architectures(in: Source(size: size) { offset, count in
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        })
    }

    public static func architectures(in data: Data) throws -> Set<MacCPUArchitecture> {
        try architectures(in: Source(size: UInt64(data.count)) { offset, count in
            data.dropFirst(Int(offset)).prefix(count)
        })
    }

    // MARK: - Header layout (<mach-o/loader.h>, <mach-o/fat.h>)

    /// Magic numbers as the first four bytes of the file read in big-endian order.
    private enum Magic {
        static let thin64: UInt32 = 0xFEED_FACF
        static let thin64Swapped: UInt32 = 0xCFFA_EDFE
        static let thin32: UInt32 = 0xFEED_FACE
        static let thin32Swapped: UInt32 = 0xCEFA_EDFE
        static let fat: UInt32 = 0xCAFE_BABE
        static let fatSwapped: UInt32 = 0xBEBA_FECA
        static let fat64: UInt32 = 0xCAFE_BABF
        static let fat64Swapped: UInt32 = 0xBFBA_FECA
    }

    /// A Java class file starts with the fat magic too. Its next field is a version number of 45 or more, so a
    /// limit below that tells the two apart. Real universal files hold a handful of slices.
    private static let maxSlices: UInt32 = 30

    private struct Source {
        let size: UInt64
        let read: (_ offset: UInt64, _ count: Int) throws -> Data

        init(size: UInt64, read: @escaping (UInt64, Int) throws -> Data) {
            self.size = size
            self.read = read
        }

        func fields(at offset: UInt64, count: Int, swapped: Bool) throws -> Fields {
            guard offset <= size, UInt64(count) <= size - offset else { throw MachOReadError.truncated }
            let bytes = [UInt8](try read(offset, count))
            guard bytes.count == count else { throw MachOReadError.truncated }
            return Fields(bytes: bytes, swapped: swapped)
        }
    }

    private struct Fields {
        let bytes: [UInt8]
        let swapped: Bool

        func uint32(_ offset: Int) -> UInt32 {
            let value = bytes[offset..<(offset + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return swapped ? value.byteSwapped : value
        }

        func uint64(_ offset: Int) -> UInt64 {
            let value = bytes[offset..<(offset + 8)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return swapped ? value.byteSwapped : value
        }
    }

    private struct CPU: Hashable {
        let type: UInt32
        let subtype: UInt32

        /// The high byte of the subtype holds capability flags, not the processor.
        init(type: UInt32, subtype: UInt32) {
            self.type = type
            self.subtype = subtype & 0x00FF_FFFF
        }

        var architecture: MacCPUArchitecture? {
            switch (type, subtype) {
            case (0x0100_000C, 0), (0x0100_000C, 1): return .arm64
            case (0x0100_0007, 3): return .x86_64
            default: return nil
            }
        }
    }

    private static func architectures(in source: Source) throws -> Set<MacCPUArchitecture> {
        guard source.size >= 4 else { throw MachOReadError.notMachO }
        let magic = try source.fields(at: 0, count: 4, swapped: false).uint32(0)
        switch magic {
        case Magic.fat, Magic.fatSwapped:
            return try fatArchitectures(in: source, swapped: magic == Magic.fatSwapped, is64: false)
        case Magic.fat64, Magic.fat64Swapped:
            return try fatArchitectures(in: source, swapped: magic == Magic.fat64Swapped, is64: true)
        default:
            let cpu = try thinCPU(in: source, offset: 0, size: source.size)
            return Set([cpu.architecture].compactMap { $0 })
        }
    }

    /// The processor of the single-processor program at `offset`, checked to fit in `size` bytes.
    private static func thinCPU(in source: Source, offset: UInt64, size: UInt64) throws -> CPU {
        guard size >= 4 else { throw MachOReadError.truncated }
        let magic = try source.fields(at: offset, count: 4, swapped: false).uint32(0)
        let headerSize: Int
        switch magic {
        case Magic.thin64, Magic.thin64Swapped: headerSize = 32
        case Magic.thin32, Magic.thin32Swapped: headerSize = 28
        default: throw MachOReadError.notMachO
        }
        guard size >= UInt64(headerSize) else { throw MachOReadError.truncated }
        let swapped = magic == Magic.thin64Swapped || magic == Magic.thin32Swapped
        let header = try source.fields(at: offset, count: headerSize, swapped: swapped)
        let loadCommandsSize = UInt64(header.uint32(20))
        guard loadCommandsSize <= size - UInt64(headerSize) else { throw MachOReadError.truncated }
        return CPU(type: header.uint32(4), subtype: header.uint32(8))
    }

    private static func fatArchitectures(in source: Source, swapped: Bool, is64: Bool) throws -> Set<MacCPUArchitecture> {
        let sliceCount = try source.fields(at: 4, count: 4, swapped: swapped).uint32(0)
        guard sliceCount > 0 else { throw MachOReadError.malformed("no slices") }
        guard sliceCount <= maxSlices else { throw MachOReadError.notMachO }
        let entrySize = is64 ? 32 : 20
        let tableEnd = 8 + UInt64(sliceCount) * UInt64(entrySize)

        var cpus: Set<CPU> = []
        for index in 0..<Int(sliceCount) {
            let entry = try source.fields(at: 8 + UInt64(index * entrySize), count: entrySize, swapped: swapped)
            let cpu = CPU(type: entry.uint32(0), subtype: entry.uint32(4))
            let offset = is64 ? entry.uint64(8) : UInt64(entry.uint32(8))
            let size = is64 ? entry.uint64(16) : UInt64(entry.uint32(12))
            guard offset >= tableEnd else { throw MachOReadError.malformed("a slice overlaps the header") }
            guard offset <= source.size, size <= source.size - offset else { throw MachOReadError.truncated }
            // The table alone is a claim. The slice must hold a program for that same processor.
            let found: CPU
            do {
                found = try thinCPU(in: source, offset: offset, size: size)
            } catch MachOReadError.notMachO {
                // The file as a whole claims to be a program, so a caller must not skip it as something else.
                throw MachOReadError.malformed("a slice is not a program")
            }
            guard found == cpu else {
                throw MachOReadError.malformed("a slice is not for the processor the header names")
            }
            guard cpus.insert(cpu).inserted else { throw MachOReadError.malformed("two slices for one processor") }
        }
        return Set(cpus.compactMap(\.architecture))
    }
}
