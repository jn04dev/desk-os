import Foundation
import Testing
@testable import DeskCore

@Suite("AudioFrameCodec")
struct AudioFrameCodecTests {
    @Test("Packs and unpacks 16kHz matching TypeScript wire format")
    func packAndUnpack16kHzMatchesTypeScriptWireFormat() throws {
        let pcm = Data([0x02, 0x01, 0xFF, 0xFF])
        let packed = try AudioFrameCodec.pack(pcm16: pcm, sampleRate: 16_000, flags: 0x03)

        // 16000 == 0x3E80 big-endian
        #expect(Array(packed) == [0x01, 0x3E, 0x80, 0x03, 0x02, 0x01, 0xFF, 0xFF])

        let unpacked = try AudioFrameCodec.unpack(packed)
        #expect(unpacked.sampleRate == 16_000)
        #expect(unpacked.flags == 0x03)
        #expect(unpacked.pcm16 == pcm)
    }

    @Test("Packs and unpacks 24kHz downstream frame")
    func packAndUnpack24kHzDownstreamFrame() throws {
        let pcm = Data([0x00, 0x10, 0x00, 0x20])
        let packed = try AudioFrameCodec.pack(pcm16: pcm, sampleRate: 24_000)
        // 24000 == 0x5DC0 big-endian
        #expect(Array(packed.prefix(4)) == [0x01, 0x5D, 0xC0, 0x00])
        let unpacked = try AudioFrameCodec.unpack(packed)
        #expect(unpacked.sampleRate == 24_000)
        #expect(unpacked.pcm16 == pcm)
    }

    @Test("Rejects invalid frames, bad magic, odd lengths, and out-of-range rates")
    func rejectsInvalidFramesAndBounds() {
        #expect(throws: AudioFrameError.sampleRateOutOfRange(4_000)) {
            try AudioFrameCodec.pack(pcm16: Data([0x00, 0x00]), sampleRate: 4_000)
        }
        #expect(throws: AudioFrameError.sampleRateOutOfRange(96_000)) {
            try AudioFrameCodec.pack(pcm16: Data([0x00, 0x00]), sampleRate: 96_000)
        }
        #expect(throws: AudioFrameError.oddByteLength(3)) {
            try AudioFrameCodec.pack(pcm16: Data([0x00, 0x01, 0x02]), sampleRate: 16_000)
        }
        #expect(throws: AudioFrameError.frameTooShort(3)) {
            try AudioFrameCodec.unpack(Data([0x01, 0x3E, 0x80]))
        }
        #expect(throws: AudioFrameError.invalidMagic(0x02)) {
            try AudioFrameCodec.unpack(Data([0x02, 0x3E, 0x80, 0x00]))
        }
        #expect(throws: AudioFrameError.oddByteLength(1)) {
            try AudioFrameCodec.unpack(Data([0x01, 0x3E, 0x80, 0x00, 0xFF]))
        }
    }

    @Test("Computes normalized RMS for silence and loud signal")
    func normalizedRMSComputesSilenceAndSignal() {
        let silence = Data(repeating: 0, count: 64)
        #expect(AudioFrameCodec.normalizedRMS(pcm16: silence) < 0.0001)

        var loud = Data()
        for _ in 0..<32 {
            var sample = Int16(16_384).littleEndian
            withUnsafeBytes(of: &sample) { loud.append(contentsOf: $0) }
        }
        #expect(AudioFrameCodec.normalizedRMS(pcm16: loud) > 0.9)
    }
}
