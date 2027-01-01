import Foundation

// Synthetic samples only. No Bluetooth or microphone access.
@main
struct BLEVoiceTests {
    private static func rejects(_ operation: @autoclosure () throws -> Data,
                                file: StaticString = #fileID, line: UInt = #line) {
        do { _ = try operation() } catch { return }
        preconditionFailure("Expected malformed input to be rejected", file: file, line: line)
    }

    private static func pcm(_ samples: [Int16]) -> Data {
        samples.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }

    private static func roundTrip(_ data: Data) throws -> Data {
        let frame = try BLEVoice.pack(data)
        let decoded = try BLEVoice.unpack(frame)
        precondition(frame.count == 8 + data.count / 8 && decoded.count == data.count)
        return decoded
    }

    static func main() throws {
        let silence = Data(count: 3840)
        let packet = try BLEVoice.pack(silence)
        let quiet = try roundTrip(silence)
        precondition(packet.count == 488 && quiet == silence)
        precondition(packet.prefix(8) == Data([0x42, 0x56, 1, 0, 0xc0, 3, 0, 0]))
        for level: Int16 in [.min, -1, 0, 1, .max] {
            let constant = pcm(Array(repeating: level, count: 1920))
            let decoded = try roundTrip(constant)
            precondition(decoded == constant)
        }
        for n in [1, 2, 3, 4, 31, 56, 159, 500, 959, 960] {
            let extreme: [Int16] = (0..<(n * 2)).map { ($0 / 2).isMultiple(of: 2) ? .min : .max }
            let decoded = try roundTrip(pcm(extreme))
            precondition(decoded.prefix(2) == Data([0, 128]))
        }
        // Known low/high nibble ordering and signed interpolation, independent of the encoder.
        // Start 0, step 7, code 7 -> 11. Next step 16, code 15 -> -19.
        let sample = try BLEVoice.unpack(Data([0x42, 0x56, 1, 0, 3, 0, 0, 0, 0xf7]))
        precondition(sample == pcm([0, 2, 8, 3, -11, -19]))
        print("OK · 3840 B → 488 B → 3840 B，静音、极值、任意对齐、独立解码向量")

        // Several speech-band components, without compensating for delay or level.
        let tones = [(173.0, 8500.0), (440.0, 5500.0), (850.0, 3500.0),
                     (1550.0, 2250.0), (2650.0, 1100.0)]
        var samples = [Int16]()
        for i in 0..<1920 {
            let phase = 2 * Double.pi * Double(i) / 16_000
            let value = tones.reduce(0.0) { $0 + $1.1 * sin($1.0 * phase) }
            samples.append(Int16(value.rounded()))
        }
        let input = pcm(samples)
        let frame = try BLEVoice.pack(input)
        let decoded = try roundTrip(input)
        _ = try roundTrip(silence)
        let replay = try BLEVoice.pack((Data([0]) + input).dropFirst())
        let second = try BLEVoice.unpack((Data([0]) + frame).dropFirst())
        precondition(frame == replay && decoded == second)
        var signal = 0.0, noise = 0.0
        for i in samples.indices {
            let index = i * 2
            let actual = Int16(bitPattern: UInt16(decoded[index]) | UInt16(decoded[index + 1]) << 8)
            let reference = Double(samples[i])
            let error = Double(actual) - reference
            signal += reference * reference
            noise += error * error
        }
        let snr = 10 * log10(signal / noise)
        print(String(format: "合成语音频段信噪比 %.2f dB", snr))
        precondition(snr > 19)

        for size in [0, 1, 2, 3, 5, 3839, 3841, 3844, 9999] {
            rejects(try BLEVoice.pack(Data(count: size)))
        }
        for n in 0..<packet.count { rejects(try BLEVoice.unpack(packet.prefix(n))) }
        rejects(try BLEVoice.unpack(packet + Data([0])))
        for (offset, value) in [(0, 0), (1, 0), (2, 2), (3, 89), (3, 255),
                                (4, 193), (5, 0), (5, 255), (487, 16)] {
            var bad = packet
            bad[offset] = UInt8(value)
            rejects(try BLEVoice.unpack(bad))
        }
        rejects(try BLEVoice.unpack(Data([0x42, 0x56, 1, 0, 0, 0, 0, 0])))
        print("OK · 帧间独立与确定性，拒绝错误版本、索引、长度、截断、越界和非零填充")
    }
}
