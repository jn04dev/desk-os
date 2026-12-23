import Foundation

public enum AudioFrameError: Error, Equatable, LocalizedError, Sendable {
    case sampleRateOutOfRange(Int)
    case oddByteLength(Int)
    case frameTooShort(Int)
    case invalidMagic(UInt8)

    public var errorDescription: String? {
        switch self {
        case .sampleRateOutOfRange(let sr):
            return "Audio sample rate out of range: \(sr) Hz"
        case .oddByteLength(let count):
            return "PCM16 audio payload must have an even byte length (got \(count))"
        case .frameTooShort(let count):
            return "Audio frame too short (\(count) bytes)"
        case .invalidMagic(let magic):
            return "Unexpected audio frame magic byte: \(magic)"
        }
    }
}

public struct AudioFrame: Sendable, Equatable {
    public let sampleRate: Int
    public let flags: UInt8
    public let pcm16: Data

    public init(sampleRate: Int, flags: UInt8 = 0, pcm16: Data) {
        self.sampleRate = sampleRate
        self.flags = flags
        self.pcm16 = pcm16
    }
}

/// Byte-for-byte Swift port of `@desk-v2/schema`'s `packAudioFrame` / `unpackAudioFrame`.
/// Frame layout:
///   byte 0: magic (0x01)
///   byte 1..2: big-endian uint16 sampleRate (8000...48000)
///   byte 3: uint8 flags
///   byte 4..N: little-endian signed 16-bit PCM samples (even byte length)
public enum AudioFrameCodec {
    public static func pack(pcm16: Data, sampleRate: Int = 16_000, flags: UInt8 = 0) throws -> Data {
        guard sampleRate >= DeskProtocolConstants.minSampleRate,
              sampleRate <= DeskProtocolConstants.maxSampleRate
        else {
            throw AudioFrameError.sampleRateOutOfRange(sampleRate)
        }
        guard pcm16.count % 2 == 0 else {
            throw AudioFrameError.oddByteLength(pcm16.count)
        }

        var out = Data(capacity: 4 + pcm16.count)
        let rateU16 = UInt16(sampleRate)
        out.append(DeskProtocolConstants.audioMagic)
        out.append(UInt8((rateU16 >> 8) & 0xff))
        out.append(UInt8(rateU16 & 0xff))
        out.append(flags)
        out.append(pcm16)
        return out
    }

    public static func unpack(_ frame: Data) throws -> AudioFrame {
        guard frame.count >= 4 else {
            throw AudioFrameError.frameTooShort(frame.count)
        }
        let b0 = frame[frame.startIndex]
        guard b0 == DeskProtocolConstants.audioMagic else {
            throw AudioFrameError.invalidMagic(b0)
        }
        let b1 = UInt16(frame[frame.index(frame.startIndex, offsetBy: 1)])
        let b2 = UInt16(frame[frame.index(frame.startIndex, offsetBy: 2)])
        let sampleRate = Int((b1 << 8) | b2)
        guard sampleRate >= DeskProtocolConstants.minSampleRate,
              sampleRate <= DeskProtocolConstants.maxSampleRate
        else {
            throw AudioFrameError.sampleRateOutOfRange(sampleRate)
        }
        let flags = frame[frame.index(frame.startIndex, offsetBy: 3)]
        let payloadStart = frame.index(frame.startIndex, offsetBy: 4)
        let payload = frame.subdata(in: payloadStart..<frame.endIndex)
        guard payload.count % 2 == 0 else {
            throw AudioFrameError.oddByteLength(payload.count)
        }
        return AudioFrame(sampleRate: sampleRate, flags: flags, pcm16: payload)
    }

    /// Whether any sample reaches the level Desk Server counts as reply sound (`SIGNAL_PEAK_THRESHOLD`,
    /// about -49 dBFS). Anything below it is the silence the audio bridge pads a reply with.
    public static func isAudible(pcm16: Data) -> Bool {
        pcm16.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - 1, by: 2).contains { offset in
                Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)).magnitude >= 120
            }
        }
    }

    /// Computes normalized RMS energy in [0.0, 1.0] for little-endian Int16 PCM bytes.
    public static func normalizedRMS(pcm16: Data) -> Float {
        let sampleCount = pcm16.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSquares: Double = 0
        pcm16.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1])
                let sample = Int16(bitPattern: lo | (hi << 8))
                let norm = Double(sample) / 32768.0
                sumSquares += norm * norm
            }
        }
        let rms = sqrt(sumSquares / Double(sampleCount))
        // Mild speech gain curve so normal voice fills ~0.2..0.95 of the dock bars.
        return Float(min(1.0, rms * 3.2))
    }
}
