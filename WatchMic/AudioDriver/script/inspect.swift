// Read only. Does not open an audio stream or change preferences.
import Foundation
import CoreAudio

let wanted = "local.deskferry.watchmic.input"
let system = AudioObjectID(kAudioObjectSystemObject)
let input = kAudioObjectPropertyScopeInput
let output = kAudioObjectPropertyScopeOutput
func values(_ id: UInt32, _ key: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> [UInt32]? {
    var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
    var length: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &length) == noErr,
          length.isMultiple(of: 4) else { return nil }
    if length == 0 { return [] }
    var ids = [UInt32](repeating: 0, count: Int(length / 4))
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &length, &ids) == noErr else { return nil }
    return Array(ids.prefix(Int(length / 4)))
}
func string(_ id: UInt32, _ key: UInt32) -> String? {
    var a = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    var text: Unmanaged<CFString>?
    var length = UInt32(MemoryLayout.size(ofValue: text))
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &length, &text) == noErr else { return nil }
    return text?.takeRetainedValue() as String?
}
guard let devices = values(system, kAudioHardwarePropertyDevices) else { exit(3) }
let matching = devices.filter { string($0, kAudioDevicePropertyDeviceUID) == wanted }
guard matching.count == 1, let d = matching.first else {
    print("匹配的独立声卡数量：\(matching.count)。未把旧版临时设备计入。")
    exit(matching.isEmpty ? 2 : 3)
}
var a = AudioObjectPropertyAddress(mSelector: 0x64667063, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
var canWrite: DarwinBoolean = false
guard let plugin = values(system, kAudioHardwarePropertyPlugInList)?.first(where: {
          string($0, kAudioPlugInPropertyBundleID) == "local.deskferry.watchmic.driver"
      }),
      values(plugin, kAudioPlugInPropertyDeviceList) == [d],
      values(d,kAudioDevicePropertyDeviceCanBeDefaultDevice,input) == [1],
      values(d,kAudioDevicePropertyIsHidden) == [0],
      values(d,kAudioDevicePropertyDeviceIsAlive) == [1],
      values(d,kAudioDevicePropertyTransportType) == [kAudioDeviceTransportTypeVirtual],
      values(d,kAudioDevicePropertyStreams,input)?.count == 1,
      values(d,kAudioDevicePropertyStreams,output) == [],
      AudioObjectIsPropertySettable(d, &a, &canWrite) == noErr, canWrite.boolValue
else { print("所需设备属性不完整，请勿继续切换。"); exit(3) }
print("已核对设备、驱动、输入资格、无输出流与写入属性。当前默认输入是否为屏渡", values(system,kAudioHardwarePropertyDefaultInputDevice) == [d])
