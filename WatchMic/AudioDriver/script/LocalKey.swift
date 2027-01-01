// Generate a signing key outside git for the local receiver only. The driver
// contains the public part. No developer identity or Bluetooth secrets here.
import Foundation
import CryptoKit
import Darwin

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let keyFile = dir.appendingPathComponent("sender.x963")
let header = dir.appendingPathComponent("SenderPublic.h")
let key: P256.Signing.PrivateKey
if FileManager.default.fileExists(atPath: keyFile.path) {
    var info = stat()
    guard lstat(keyFile.path, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1,
          (info.st_mode & S_IFMT) == S_IFREG, (info.st_mode & 0o077) == 0 else { exit(2) }
    key = try P256.Signing.PrivateKey(x963Representation: Data(contentsOf: keyFile))
} else {
    key = P256.Signing.PrivateKey()
    try key.x963Representation.write(to: keyFile, options: .withoutOverwriting)
    guard chmod(keyFile.path, 0o600) == 0 else { exit(3) }
}
let bytes = key.publicKey.x963Representation.map { String($0) }.joined(separator: ",")
try "static const unsigned char kSenderPublic[65] = {\(bytes)};\n".write(to: header, atomically: true, encoding: .utf8)
