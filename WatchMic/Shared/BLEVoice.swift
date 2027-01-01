import Foundation

/// One self-contained speech frame. Input and output are signed 16-bit LE,
/// mono, 16 kHz. No prediction state crosses a dropped Bluetooth frame.
enum BLEVoice {
    enum Failure: Error { case invalidPCM, invalidFrame }

    // BV, version, IMA index, 8 kHz sample count (LE), first sample (LE).
    // Subsequent IMA nibbles are low-first; any unused high nibble is zero.
    private static let header = 8
    private static let maxSamples = 960 // 120 ms at 8 kHz
    private static let steps = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272,
        2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132,
        7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500,
        20350, 22385, 24623, 27086, 29794, 32767
    ]
    private static let indexChange = [-1, -1, -1, -1, 2, 4, 6, 8]

    private struct IMA {
        var sample: Int
        var index: Int

        mutating func encode(_ target: Int) -> Int {
            var distance = abs(target - sample)
            var code = target < sample ? 8 : 0
            let step = steps[index]
            if distance >= step { code |= 4; distance -= step }
            if distance >= step >> 1 { code |= 2; distance -= step >> 1 }
            if distance >= step >> 2 { code |= 1 }
            apply(code)
            return code
        }

        mutating func apply(_ code: Int) {
            let step = steps[index]
            var change = step >> 3
            if code & 4 != 0 { change += step }
            if code & 2 != 0 { change += step >> 1 }
            if code & 1 != 0 { change += step >> 2 }
            sample = Int(Int16(clamping: sample + (code & 8 == 0 ? change : -change)))
            index = max(0, min(steps.count - 1, index + indexChange[code & 7]))
        }
    }

    static func pack(_ pcm: Data) throws -> Data {
        guard (4...maxSamples * 4).contains(pcm.count), pcm.count.isMultiple(of: 4)
        else { throw Failure.invalidPCM }
        let count = pcm.count / 4
        return pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data in
            func average(_ i: Int) -> Int {
                let a = bytes.loadUnaligned(fromByteOffset: i * 4, as: Int16.self)
                let b = bytes.loadUnaligned(fromByteOffset: i * 4 + 2, as: Int16.self)
                return (Int(Int16(littleEndian: a)) + Int(Int16(littleEndian: b))) / 2
            }
            let first = average(0)
            let initialDelta = count > 1 ? abs(average(1) - first) : 0
            let initialIndex = steps.firstIndex { $0 * 7 >= initialDelta * 4 } ?? (steps.count - 1)
            var state = IMA(sample: first, index: initialIndex)
            var frame = Data([0x42, 0x56, 1, UInt8(initialIndex), UInt8(truncatingIfNeeded: count),
                              UInt8(count >> 8), UInt8(truncatingIfNeeded: first),
                              UInt8(truncatingIfNeeded: first >> 8)])
            frame.reserveCapacity(header + count / 2)
            for i in stride(from: 1, to: count, by: 2) {
                let low = state.encode(average(i))
                let high = i + 1 < count ? state.encode(average(i + 1)) : 0
                frame.append(UInt8(low | high << 4))
            }
            return frame
        }
    }

    static func unpack(_ payload: Data) throws -> Data {
        guard (header...(header + maxSamples / 2)).contains(payload.count)
        else { throw Failure.invalidFrame }
        return try payload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data in
            let count = Int(bytes[4]) | Int(bytes[5]) << 8
            let index = Int(bytes[3])
            guard bytes[0] == 0x42, bytes[1] == 0x56, bytes[2] == 1, steps.indices.contains(index),
                  (1...maxSamples).contains(count), bytes.count == header + count / 2,
                  !count.isMultiple(of: 2) || bytes[bytes.count - 1] & 0xf0 == 0
            else { throw Failure.invalidFrame }
            let first = Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: 6, as: Int16.self)))
            var state = IMA(sample: first, index: index)
            var output = [Int16]()
            output.reserveCapacity(count * 2)
            output.append(Int16(first).littleEndian)
            // Pair averaging places each sample midway between two output
            // positions. Interpolate at 1/4 and 3/4 to avoid a half-sample lag.
            for i in 0..<(count - 1) {
                let pair = Int(bytes[header + i / 2])
                let previous = state.sample
                state.apply(i.isMultiple(of: 2) ? pair & 15 : pair >> 4)
                output.append(Int16((3 * previous + state.sample) / 4).littleEndian)
                output.append(Int16((previous + 3 * state.sample) / 4).littleEndian)
            }
            output.append(Int16(state.sample).littleEndian)
            return output.withUnsafeBytes { Data($0) }
        }
    }
}
