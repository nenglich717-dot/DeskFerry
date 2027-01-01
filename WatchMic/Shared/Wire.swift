import Foundation
import CryptoKit

enum MicError: String, LocalizedError {
    case invalid = "配对或音频数据无效"
    case busy = "请在 Mac 上允许配对，再试一次"
    case keychain = "无法访问本机配对钥匙串"
    case expired = "连接已过期"
    case offline = "暂时连不上 Mac，请检查蓝牙接收"
    var errorDescription: String? { rawValue }
}

enum Wire {
    static let maxBytes = 12000
    static let maximumAge: TimeInterval = 0.85
    static let silenceAfter: TimeInterval = 0.68
    static let context = Data("DeskFerry WatchMic v1".utf8)
    // Each message is independently authenticated. Never accept a reflected reply
    // as a request. Only sealed sound frames travel over Bluetooth.
    enum Role: String { case watch, mac }
    struct Frame: Codable {
        enum Kind: String, Codable { case ready, open, sound, stop, ack, retry, probe }
        let kind: Kind
        let id: UUID
        var stream: UUID?
        var index: UInt64 = 0
        var timestamp = Date().timeIntervalSince1970
        var pcm: Data?
        func reply(_ kind: Kind = .ack, token: UUID? = nil) -> Frame {
            Frame(kind: kind, id: id, stream: token ?? stream, index: index)
        }
    }
    struct Keys {
        private let watch: SymmetricKey
        private let mac: SymmetricKey
        init(_ secret: Data) throws {
            guard secret.count == 32 else { throw MicError.invalid }
            func key(_ role: Role) -> SymmetricKey {
                HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Wire.context,
                                       info: Data(role.rawValue.utf8), outputByteCount: 32)
            }
            watch = key(.watch)
            mac = key(.mac)
        }
        func seal(_ frame: Frame, from role: Role) throws -> Data {
            let data = try JSONEncoder().encode(frame)
            return try ChaChaPoly.seal(data, using: role == .mac ? mac : watch, authenticating: Wire.context).combined
        }
        func read(_ data: Data, from role: Role) throws -> Frame {
            guard data.count <= maxBytes else { throw MicError.invalid }
            let body = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data),
                using: role == .mac ? mac : watch, authenticating: Wire.context)
            let frame = try JSONDecoder().decode(Frame.self, from: body)
            guard abs(frame.timestamp - Date().timeIntervalSince1970) < 12 else { throw MicError.expired }
            return frame
        }
    }
}

// The watch commits to its ephemeral key before it receives the Mac key.
// No PIN is transmitted or used as an encryption key. Both screens display a
// short authentication string; the Mac user explicitly approves one attempt.
struct Handshake {
    private let key = Curve25519.KeyAgreement.PrivateKey()
    var publicKey: Data { key.publicKey.rawRepresentation }
    var commitment: Data { Data(SHA256.hash(data: publicKey)) }
    struct Pair {
        let secret: Data
        let code: String
    }
    func pair(with peer: Data, as role: Wire.Role) throws -> Pair {
        guard peer.count == 32 else { throw MicError.invalid }
        let other = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
        let shared = try key.sharedSecretFromKeyAgreement(with: other)
        let transcript = role == .watch ? publicKey + peer : peer + publicKey
        let result = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Wire.context,
            sharedInfo: transcript, outputByteCount: 36).withUnsafeBytes { Data($0) }
        let number = result.suffix(4).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) } % 1_000_000
        return Pair(secret: Data(result.prefix(32)), code: String(format: "%06d", Int(number)))
    }
}

struct ApprovalWindow {
    private let handshake = Handshake()
    private var commitment: Data?
    private(set) var pair: Handshake.Pair?
    private let start = ContinuousClock.now
    var active: Bool { start.duration(to: .now) < .seconds(90) }
    #if DESKFERRY_HAL
    var timeLeft: Duration { ContinuousClock.now.duration(to: start + .seconds(90)) }
    #endif
    mutating func begin(_ hash: Data) throws -> Data {
        guard active, hash.count == 32, commitment == nil else { throw MicError.busy }
        commitment = hash
        return handshake.publicKey
    }
    mutating func reveal(_ peer: Data) throws {
        guard active, pair == nil, peer.count == 32, commitment == Data(SHA256.hash(data: peer)) else {
            throw MicError.invalid
        }
        pair = try handshake.pair(with: peer, as: .mac)
    }
}

// The token is issued by the Mac and becomes invalid on stop, timeout or a
// new session. Delayed, duplicated or reordered audio never restarts a stream.
struct StreamGate {
    typealias Frame = Wire.Frame
    struct Outcome {
        var response: Frame
        var flush = false
        var sound: Data?
    }
    private(set) var id: UUID?
    private var token: UUID?
    private var index: UInt64 = 0
    private var latest = 0.0
    private var lastOpen: TimeInterval = -.infinity
    private var closed = [UUID: TimeInterval]()
    private(set) var live = false
    #if DESKFERRY_HAL
    var expiresAt: TimeInterval? { token == nil ? nil : latest + Wire.silenceAfter }
    #endif

    mutating func expire(at uptime: TimeInterval) -> Bool {
        guard token != nil, uptime - latest >= Wire.silenceAfter else { return false }
        token = nil
        live = false
        return true
    }
    mutating func receive(_ f: Frame, now: TimeInterval, uptime: TimeInterval) throws -> Outcome {
        guard abs(now - f.timestamp) < 12 else { throw MicError.expired }
        closed = closed.filter { $0.value > uptime }
        switch f.kind {
        case .ready: return Outcome(response: f.reply())
        case .open:
            guard f.timestamp > lastOpen, abs(now - f.timestamp) < 3, closed[f.id] == nil,
                  f.stream == nil, f.pcm == nil else { throw MicError.expired }
            lastOpen = f.timestamp
            id = f.id
            token = UUID()
            index = 0
            latest = uptime
            live = false
            return Outcome(response: f.reply(token: token), flush: true)
        case .stop:
            closed[f.id] = uptime + 15
            guard f.id == id else { return Outcome(response: f.reply()) }
            id = nil
            token = nil
            live = false
            return Outcome(response: f.reply(), flush: true)
        case .sound:
            let stale = expire(at: uptime)
            guard id == f.id, let token, token == f.stream, closed[f.id] == nil else {
                return Outcome(response: f.reply(.retry), flush: stale)
            }
            guard let data = f.pcm, (2...6400).contains(data.count), data.count.isMultiple(of: 2) else {
                throw MicError.invalid
            }
            guard abs(now - f.timestamp) <= Wire.maximumAge else { return Outcome(response: f.reply(.retry)) }
            guard f.index > index else {
                return Outcome(response: f.reply())
            }
            let gap = f.index > index + 1
            latest = uptime
            live = true
            index = f.index
            return Outcome(response: f.reply(), flush: gap, sound: data)
        default: throw MicError.invalid
        }
    }
}
