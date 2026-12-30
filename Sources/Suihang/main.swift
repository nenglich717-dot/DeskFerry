import Foundation
import LinkCore
import CoreGraphics

umask(0o077)
let home = FileManager.default.homeDirectoryForCurrentUser
let root = home.appendingPathComponent("Library/Application Support/Suihang")
let pin = root.appendingPathComponent("target")
let args = Array(CommandLine.arguments.dropFirst())

do {
    if args == ["probe"] {
        try Sidecar().probe()
        let session = CGSessionCopyCurrentDictionary() as? [String:Any]
        print("控制台已登录",session?[kCGSessionLoginDoneKey as String] as? Bool == true,
              "当前账户",session?[kCGSessionUserIDKey as String] as? UInt32 == getuid(),
              "前台",session?[kCGSessionOnConsoleKey as String] as? Bool == true)
    } else if args.count == 2, args[0] == "pin" {
        let found = try Sidecar().nearby.filter { $0.name == args[1] }
        guard found.count == 1 else { throw Failure("同名 iPad 数量不是一台，停止绑定。") }
        let data = Data(found[0].id.uuidString.utf8)
        if FileManager.default.fileExists(atPath: pin.path) {
            guard try Data(contentsOf: pin) == data else { throw Failure("已绑定其他设备，未覆盖。") }
        } else {
            try data.write(to: pin,options: .withoutOverwriting)
        }
        print("已锁定随航目标",found[0].name)
    } else if args == ["hold-display"] {
        do { try holdDisplay() } catch let e as Failure { note(e.description); throw e }
    } else if args == ["test-display"] {
        try holdDisplay(smoke:true)
    } else if args == ["serve"] {
        try Receiver().start()
    } else if args == ["request"] {
        try receive()
    } else if args == ["preflight"] {
        let count = try enforceConfig().count
        print("本地网络接口数量", count)
    } else {
        throw Failure("用法：Suihang probe 或 Suihang pin <iPad 名称>")
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
