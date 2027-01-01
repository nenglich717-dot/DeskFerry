import Foundation
import Security

struct SavedPair: Codable {
    var host: String
    var secret: Data
}

enum Vault {
    private static var attributes: [CFString: Any] {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword,
            kSecAttrService: "local.deskferry.watchmic.v1", kSecAttrAccount: "peer"]
        #if os(watchOS)
        return base.merging([kSecAttrSynchronizable: false]) { _, value in value }
        #else
        return base
        #endif
    }
    static func load() throws -> SavedPair? {
        var q = attributes
        q[kSecReturnData] = true
        var result: CFTypeRef?
        let rc = SecItemCopyMatching(q as CFDictionary, &result)
        if rc == errSecItemNotFound { return nil }
        guard rc == errSecSuccess, let data = result as? Data,
              let peer = try? JSONDecoder().decode(SavedPair.self, from: data),
              peer.secret.count == 32 else { throw MicError.keychain }
        return peer
    }
    static func save(_ peer: SavedPair) throws {
        var q = attributes
        let data = try JSONEncoder().encode(peer)
        #if os(watchOS)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        q[kSecValueData] = data
        let result = SecItemAdd(q as CFDictionary, nil)
        if result == errSecDuplicateItem {
            let rc = SecItemUpdate(attributes as CFDictionary, [kSecValueData:data] as CFDictionary)
            guard rc == errSecSuccess else { throw MicError.keychain }
        } else if result != errSecSuccess { throw MicError.keychain }
    }
    static func remove() throws {
        let rc = SecItemDelete(attributes as CFDictionary)
        guard rc == errSecSuccess || rc == errSecItemNotFound else { throw MicError.keychain }
    }
}
