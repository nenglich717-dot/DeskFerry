import Darwin
import Foundation
import SystemConfiguration
import LinkCore

let port = 49272
let executable = root.appendingPathComponent("Suihang")
let configuration = root.appendingPathComponent("sshd_config")

// The home directory and the account name are used by the system's sshd parser.
func configText(_ networks: [LAN]) throws -> String {
    let user = NSUserName()
    guard user.range(of:"^[a-zA-Z_][a-zA-Z0-9_.-]*$",options:.regularExpression) != nil,
          root.path == "/Users/" + user + "/Library/Application Support/Suihang",
          geteuid() != 0, !networks.isEmpty else { throw Failure("没有可用的本地网络，或当前账户不适用。") }
    let listeners = networks.map { "ListenAddress " + $0.ip }.joined(separator:"\n")
    let users = Set(networks.map { user + "@" + $0.cidr }).sorted().joined(separator:" ")
    return """
    Port \(port)
    AddressFamily inet
    \(listeners)
    AllowUsers \(users)
    HostKey "\(root.path)/host_ed25519"
    PidFile none
    UseDNS no
    AuthorizedKeysFile "\(root.path)/paired_key"
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PubkeyAcceptedAlgorithms ssh-ed25519
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    HostbasedAuthentication no
    PermitEmptyPasswords no
    PermitRootLogin no
    StrictModes yes
    UsePAM no
    PermitUserEnvironment no
    PermitUserRC no
    PermitTTY no
    PermitTunnel no
    DisableForwarding yes
    X11Forwarding no
    AllowAgentForwarding no
    AllowTcpForwarding no
    AllowStreamLocalForwarding no
    MaxSessions 1
    MaxStartups 3:50:6
    MaxAuthTries 2
    LoginGraceTime 15
    UnusedConnectionTimeout 20
    ChannelTimeout session=45s
    PrintMotd no
    PrintLastLog no
    LogLevel ERROR
    ForceCommand exec '\(executable.path)' request

    """
}

func interfaces() throws -> [LAN] {
    var start: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&start) == 0 else { throw Failure("无法读取本地接口。") }
    defer { freeifaddrs(start) }
    var networks = [LAN]()
    var cursor = start
    while let entry = cursor?.pointee {
        cursor = entry.ifa_next
        guard entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_RUNNING) != 0,
              let addr = entry.ifa_addr, let mask = entry.ifa_netmask, addr.pointee.sa_family == AF_INET else { continue }
        func number(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
            p.withMemoryRebound(to:sockaddr_in.self, capacity:1) { UInt32(bigEndian:$0.pointee.sin_addr.s_addr) }
        }
        if let lan = LAN(interface:String(cString:entry.ifa_name),address:number(addr),mask:number(mask)),
           !networks.contains(lan) { networks.append(lan) }
    }
    return networks.sorted()
}

// Only local operational events. No commands, addresses, secrets, or user-supplied text.
func note(_ text: String) {
    let url = root.appendingPathComponent("events.log")
    let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return }
    defer { close(fd) }
    guard flock(fd,LOCK_EX) == 0 else { return }
    if lseek(fd,0,SEEK_END) > 65536 { _ = ftruncate(fd,0) }
    let value = ISO8601DateFormatter().string(from:Date()) + " " + text + "\n"
    value.withCString { _ = write(fd,$0,strlen($0)) }
}

func enforceConfig() throws -> [LAN] {
    let local = try interfaces()
    if !local.isEmpty {
        try Data(configText(local).utf8).write(to:configuration,options:.atomic)
        let check = Process()
        check.executableURL = URL(fileURLWithPath:"/usr/sbin/sshd")
        check.arguments = ["-t","-f",configuration.path]
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0 else { throw Failure("受限 SSH 设置校验未通过。") }
    }
    return local
}

final class Receiver {
    private let screenRequests = DisplayRequestHandler()
    var server: Process?
    private var networks = [LAN]()
    private var store: SCDynamicStore?
    private var stopSources = [DispatchSourceSignal]()

    private func stop() {
        let old = server
        server = nil
        if let old, old.isRunning { old.terminate(); old.waitUntilExit() }
    }
    // Respond only to address changes. The receiver never starts Sidecar on login or network changes.
    func refresh() throws {
        guard try interfaces() != networks || server == nil else { return }
        stop()
        networks = try enforceConfig()
        guard !networks.isEmpty else { note("等待本地网络"); return }
        let child = Process()
        child.executableURL = URL(fileURLWithPath:"/usr/sbin/sshd")
        child.arguments = ["-D","-e","-f",configuration.path]
        child.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "HOME":home.path,
                             "USER":NSUserName(),"LANG":"en_US.UTF-8"]
        child.standardInput = FileHandle.nullDevice
        child.terminationHandler = { [weak self] child in
            DispatchQueue.main.async {
                if self?.server === child {
                    note("接收端退出 \(child.terminationStatus)")
                    exit(1)
                }
            }
        }
        try child.run()
        server = child
        note("等待 iPad 请求")
    }

    func start() throws -> Never {
        guard URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL.path == executable.path else {
            throw Failure("仅允许从安装目录启动接收端。")
        }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal:sig,queue:.main)
            source.setEventHandler { [self] in screenRequests.stop(); stop(); exit(0) }
            source.resume()
            stopSources.append(source)
        }
        var ctx = SCDynamicStoreContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        let cb: SCDynamicStoreCallBack = { _,_,ptr in
            guard let ptr else { return }
            let receiver = Unmanaged<Receiver>.fromOpaque(ptr).takeUnretainedValue()
            do { try receiver.refresh() } catch { note("网络更新失败"); exit(1) }
        }
        guard let watcher = SCDynamicStoreCreate(nil,"local.suihang.ipad" as CFString,cb,&ctx),
              SCDynamicStoreSetNotificationKeys(watcher,["State:/Network/Global/IPv4"] as CFArray,
                  ["State:/Network/Interface/en[01]/IPv4","State:/Network/Interface/en[01]/Link"] as CFArray),
              SCDynamicStoreSetDispatchQueue(watcher,DispatchQueue.main)
        else { throw Failure("无法订阅本地网络变更。") }
        store = watcher
        try screenRequests.listen()
        try refresh()
        dispatchMain()
    }
}

// The session worker and an incoming iPad request must not reclaim and create
// the same display at the same time. A process exit also releases this lock.
func takeLock(_ name: String) -> Int32? {
    let fd = open(root.appendingPathComponent(name).path,O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC,0o600)
    guard fd >= 0 else { return nil }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
    return fd
}

func receive() throws {
    let env = ProcessInfo.processInfo.environment
    guard let raw = env["SSH_ORIGINAL_COMMAND"], let conn = env["SSH_CONNECTION"],
          conn.split(separator:" ").last.map(String.init) == String(port), let request = Request(raw) else {
        note("拒绝未定义的操作")
        throw Failure("只允许已配对的随航指令。")
    }
    guard let fd = takeLock("session.lock") else { throw Failure("上一次请求仍在处理，请稍候。") }
    defer { close(fd) }
    guard let id = try UUID(uuidString:String(contentsOf:pin,encoding:.utf8)) else { throw Failure("缺少已绑定设备。") }
    note("收到 " + request.rawValue)
    do {
        let response = try Sidecar().apply(request,id:id)
        note(response)
        print(response)
    } catch let e as Failure {
        note(e.description)
        throw e
    }
}
