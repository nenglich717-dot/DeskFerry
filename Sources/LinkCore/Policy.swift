import Foundation

public enum Request: String {
    case connect, disconnect
    public init?(_ input: String?) {
        guard let raw = input, raw.utf8.count < 64,
              let request = Self(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self = request
    }
}

public enum Decision: Equatable {
    case already, busy, missing, connect, disconnect
    public static func plan(_ action: Request, target: UUID, nearby: Set<UUID>, active: Set<UUID>) -> Decision {
        if action == .disconnect { return active.contains(target) ? .disconnect : .already }
        if active.contains(target) { return .already }
        if !active.isEmpty { return .busy }
        return nearby.contains(target) ? .connect : .missing
    }
}

public struct LAN: Equatable, Comparable {
    public let ip: String
    public let cidr: String
    public static func < (lhs: LAN, rhs: LAN) -> Bool { lhs.ip < rhs.ip }

    // Only the built-in Wi-Fi / Ethernet ports of this Mac. Ignore VPNs and public interfaces.
    public init?(interface: String, address: UInt32, mask: UInt32) {
        guard ["en0", "en1"].contains(interface) else { return nil }
        let prefix = mask.nonzeroBitCount
        guard (8...30).contains(prefix), mask == UInt32.max << (32 - prefix) else { return nil }
        switch address {
        case 0x0a000000...0x0affffff: break
        case 0xac100000...0xac1fffff: guard prefix >= 12 else { return nil }
        case 0xc0a80000...0xc0a8ffff, 0xa9fe0000...0xa9feffff: guard prefix >= 16 else { return nil }
        default: return nil
        }
        func dotted(_ n: UInt32) -> String { [24,16,8,0].map {String((n >> $0) & 255)}.joined(separator: ".") }
        ip = dotted(address)
        cidr = dotted(address & mask) + "/" + String(prefix)
    }
}

// The macOS headless placeholder detected here is 'unkn' / 'virt'.
// Never add a substitute screen if any regular display is attached.
public struct DisplayIdentity: Equatable {
    public let vendor: UInt32
    public let product: UInt32
    public init(_ vendor: UInt32, _ product: UInt32) {
        self.vendor = vendor
        self.product = product
    }
    public static let fallback = Self(0x756e6b6e,0x76697274)
    public static let helper = Self(0x5355,0x4841)
    public static func needsHelper(_ displays: [Self]) -> Bool {
        displays.allSatisfy { $0 == .fallback }
    }
}

// Default to the tested landscape aspect ratio. The larger canvas is rendered
// on the temporary screen at 2x, then mirrored to Sidecar's landscape viewport.
public struct Desktop: Equatable {
    public let width: Int
    public let height: Int
    public let sidebar: Bool
    public var pixelsWide: Int { width * 2 }
    public var pixelsHigh: Int { height * 2 }

    public init(sidebar: Bool, moreSpace: Bool = true) {
        self.sidebar = sidebar
        width = moreSpace ? (sidebar ? 1112 : 1176) : (sidebar ? 993 : 1051)
        height = moreSpace ? 768 : 686
    }

    public func matches(_ w: Int, _ h: Int, _ pw: Int, _ ph: Int) -> Bool {
        w == width && h == height && pw == pixelsWide && ph == pixelsHigh
    }

    public var nativeSidecar: Desktop { Desktop(sidebar:sidebar, moreSpace:false) }
}
