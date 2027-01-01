import Foundation
import CryptoKit
import CoreAudio
import Darwin

struct DriverFailure: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

// One local sender key per build tree. Only its public key goes into the HAL
// bundle. Nothing here uses the Watch's pairing credentials or an Apple ID.
struct DriverPacket {
    private let key: P256.Signing.PrivateKey
    init(file: URL) throws {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DriverFailure("未找到当前声卡对应的本地发送密钥") }
        defer { close(fd) }
        var info = stat()
        var bytes = Data(repeating: 0, count: 97)
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0, info.st_size == 97,
              bytes.withUnsafeMutableBytes({ read(fd, $0.baseAddress, $0.count) }) == 97
        else { throw DriverFailure("发送密钥权限或格式不正确") }
        key = try P256.Signing.PrivateKey(x963Representation: bytes)
    }
    func signed(_ pcm: Data?) throws -> Data {
        if let pcm, pcm.count != 3840 { throw DriverFailure("手表音频长度异常") }
        var body = Data([0x44, 0x46, 0x4d, 0x31, pcm == nil ? 0 : 1, 0, 0, 0])
        var timestamp = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW).littleEndian
        withUnsafeBytes(of: &timestamp) { body.append(contentsOf: $0) }
        if let pcm { body.append(pcm) }
        let signature = try key.signature(for: body)
        body.append(signature.derRepresentation)
        return body
    }
}

@MainActor protocol DriverSink {
    func prepare() throws
    func submit(_ pcm: Data?) throws -> Bool
    func close()
}

@MainActor final class HALSink: DriverSink {
    private var endpoint: (AudioObjectID, DriverPacket)?
    private let keyFile: URL
    init(keyFile: URL = Bundle.main.bundleURL.deletingLastPathComponent()
        .appendingPathComponent("identity/sender.x963")) { self.keyFile = keyFile }
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let packet: UInt32 = 0x64667063 // dfpc
    private func addr(_ key: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private func number(_ obj: UInt32, _ selector: UInt32) -> UInt32? {
        var a = addr(selector)
        var n: UInt32 = 4, result: UInt32 = 0
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &n, &result) == noErr, n == 4 else { return nil }
        return result
    }
    private func string(_ obj: UInt32, _ selector: UInt32) -> String? {
        var a = addr(selector)
        var value: Unmanaged<CFString>?
        var n = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &n, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    private func streams(_ device: UInt32, _ scope: UInt32) -> UInt32? {
        var a = addr(kAudioDevicePropertyStreams, scope)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &n) == noErr else { return nil }
        return n / 4
    }
    // Across the process boundary HAL can set the global system object as
    // the device owner. Resolve the plug-in and its device list instead.
    private func belongsToDriver(_ device: AudioObjectID) -> Bool {
        var lookup = addr(kAudioHardwarePropertyTranslateBundleIDToPlugIn)
        var bundle = "local.deskferry.watchmic.driver" as CFString
        var plugin = AudioObjectID(kAudioObjectUnknown)
        var n: UInt32 = 4
        let status = withUnsafePointer(to: &bundle) {
            AudioObjectGetPropertyData(system, &lookup, UInt32(MemoryLayout<CFString>.size), $0, &n, &plugin)
        }
        return status == noErr && n == 4 && plugin != kAudioObjectUnknown &&
            string(plugin, kAudioPlugInPropertyBundleID) == bundle as String &&
            number(plugin, kAudioPlugInPropertyDeviceList) == device
    }
    private func verify(_ device: AudioObjectID) throws {
        var a = addr(packet)
        var writable: DarwinBoolean = false
        guard device != kAudioObjectUnknown,
              string(device, kAudioDevicePropertyDeviceUID) == InputSwitch.deviceUID,
              number(device, kAudioDevicePropertyDeviceIsAlive) == 1,
              number(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeVirtual,
              belongsToDriver(device),
              streams(device, kAudioObjectPropertyScopeInput) == 1,
              streams(device, kAudioObjectPropertyScopeOutput) == 0,
              AudioObjectIsPropertySettable(device, &a, &writable) == noErr, writable.boolValue
        else { throw DriverFailure("屏渡声卡不可用或身份不符，已停止送音") }
    }
    func prepare() throws {
        var a = addr(kAudioHardwarePropertyTranslateUIDToDevice)
        var uid = InputSwitch.deviceUID as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var n: UInt32 = 4
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<CFString>.size), $0, &n, &device)
        }
        guard status == noErr, n == 4, device != kAudioObjectUnknown else {
            throw DriverFailure("找不到屏渡独立声卡，请确认驱动已安装并载入。")
        }
        try verify(device)
        let sender = try DriverPacket(file: keyFile)
        endpoint = (device, sender)
        do { _ = try submit(nil) } catch { endpoint = nil; throw error }
    }

    func submit(_ pcm: Data?) throws -> Bool {
        guard let (device, sender) = endpoint else { throw DriverFailure("屏渡声卡未连接") }
        try verify(device)
        let reading = number(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
        // Never queue speech before an input client has opened the device.
        let sendAudio = pcm != nil && reading
        var value = try sender.signed(sendAudio ? pcm : nil) as CFData
        var a = addr(packet)
        let status = withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<CFData>.size), $0)
        }
        guard status == noErr else { throw DriverFailure("屏渡声卡未接受传输（\(status)）") }
        return sendAudio
    }
    func close() { endpoint = nil }
}
