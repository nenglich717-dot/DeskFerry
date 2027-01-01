import Foundation

enum BLEWire {
    static let host = "bluetooth"
    static let serviceID = "60E884AF-C3AB-43C5-838F-0CD986E4FF37"
    static let upID = "60E884AF-C3AB-43C5-838F-0CD986E4FF38"
    static let downID = "60E884AF-C3AB-43C5-838F-0CD986E4FF39"
    // Optional request/readback channel. Older hosts use upID and downID.
    static let pullID = "60E884AF-C3AB-43C5-838F-0CD986E4FF3A"
    private static let header = 7
    private static let limit = 2048
    struct Packet {
        let id: UInt16
        let op: UInt8
        let payload: Data
    }
    // A fragment identifies one request, byte offset and total size. There
    // is no unbounded queue, even when a peer drops a fragment or disappears.
    static func split(id: UInt16, op: UInt8, payload: Data, mtu: Int) throws -> [Data] {
        guard mtu > header, payload.count <= limit, valid(op, payload.count) else { throw MicError.invalid }
        let step = min(mtu, 512) - header
        var frames = [Data]()
        var offset = 0
        repeat {
            let n = min(step, payload.count - offset)
            var frame = Data([op, UInt8(id >> 8), UInt8(truncatingIfNeeded: id),
                              UInt8(offset >> 8), UInt8(offset & 255),
                              UInt8(payload.count >> 8), UInt8(payload.count & 255)])
            frame.append(payload.dropFirst(offset).prefix(n))
            frames.append(frame)
            offset += n
        } while offset < payload.count
        return frames
    }
    private static func valid(_ op: UInt8, _ size: Int) -> Bool {
        (op == 255 && size == 0) || ((1...3).contains(op) && (1...limit).contains(size))
    }
    struct Assembly {
        private var id: UInt16 = 0
        private var op: UInt8 = 0
        private var total = 0
        private var collected = Data()
        mutating func feed(_ fragment: Data) throws -> Packet? {
            guard (header...512).contains(fragment.count) else { self = Assembly(); throw MicError.invalid }
            let h = Array(fragment.prefix(header))
            let key = UInt16(h[1]) << 8 | UInt16(h[2])
            let offset = Int(h[3]) * 256 + Int(h[4])
            let size = Int(h[5]) * 256 + Int(h[6])
            if offset == 0 {
                collected.removeAll(keepingCapacity: true)
                id = key
                op = h[0]
                total = size
            }
            guard valid(h[0], size), id == key, op == h[0], total == size,
                  collected.count == offset, size == 0 || fragment.count > header,
                  fragment.count - header <= size - offset else {
                self = Assembly()
                throw MicError.invalid
            }
            collected.append(fragment.dropFirst(header))
            guard collected.count == size else { return nil }
            defer { self = Assembly() }
            return Packet(id: id, op: op, payload: collected)
        }
    }
}
