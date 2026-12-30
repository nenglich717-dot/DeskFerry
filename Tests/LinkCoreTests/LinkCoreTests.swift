import Foundation
import XCTest
@testable import LinkCore

final class LinkCoreTests: XCTestCase {
    func testFullScreenUsesRetinaModeOnly() {
        let full = Desktop(sidebar:false)
        XCTAssertTrue(full.matches(1176,768,2352,1536))
        XCTAssertFalse(full.matches(1176,768,1176,768))
        XCTAssertTrue(full.nativeSidecar.matches(1051,686,2102,1372))
        XCTAssertFalse(full.matches(1051,686,2102,1372))
        XCTAssertFalse(full.matches(1051,686,1051,686))
        XCTAssertFalse(full.matches(852,589,1704,1178))
        XCTAssertFalse(full.matches(993,686,1986,1372))
        let sidebar = Desktop(sidebar:true)
        XCTAssertTrue(sidebar.matches(1112,768,2224,1536))
        XCTAssertTrue(sidebar.nativeSidecar.matches(993,686,1986,1372))
        XCTAssertFalse(sidebar.matches(1051,686,2102,1372))
        for layout in [full,sidebar] {
            let native = layout.nativeSidecar
            let ratio = Double(layout.width) / Double(layout.height)
            XCTAssertEqual(ratio, Double(native.width) / Double(native.height), accuracy:0.001)
            XCTAssertEqual(Double(native.height) / Double(layout.height), 0.89, accuracy:0.01)
        }
    }
    func testOnlySupplyScreenForHeadlessMac() {
        let physical = DisplayIdentity(0x1234, 0x5678)
        let placeholder = DisplayIdentity(1970170734, 1986622068)
        XCTAssertTrue(DisplayIdentity.needsHelper([placeholder]))
        XCTAssertTrue(DisplayIdentity.needsHelper([]))
        XCTAssertFalse(DisplayIdentity.needsHelper([physical]))
        XCTAssertFalse(DisplayIdentity.needsHelper([placeholder, physical]))
        XCTAssertFalse(DisplayIdentity.needsHelper([.helper]))
        XCTAssertFalse(DisplayIdentity.needsHelper([.helper, placeholder]))
        XCTAssertFalse(DisplayIdentity.needsHelper([DisplayIdentity(0, 0)]))
    }
    func testAllowList() {
        XCTAssertEqual(Request("connect\n"), .connect)
        XCTAssertEqual(Request("disconnect"), .disconnect)
        for input: String? in [nil, "", "connect another", "connect; anything", "status", "connect\ndisconnect", "CONNECT", String(repeating:" ",count:80)+"connect"] {
            XCTAssertNil(Request(input))
        }
    }
    func testPinningAndRepeats() {
        let mine = UUID(), other = UUID()
        XCTAssertEqual(Decision.plan(.connect,target:mine,nearby:[other],active:[]), .missing)
        XCTAssertEqual(Decision.plan(.connect,target:mine,nearby:[],active:[mine]), .already)
        XCTAssertEqual(Decision.plan(.connect,target:mine,nearby:[mine,other],active:[]), .connect)
        XCTAssertEqual(Decision.plan(.connect,target:mine,nearby:[mine],active:[other]), .busy)
        XCTAssertEqual(Decision.plan(.disconnect,target:mine,nearby:[],active:[other]), .already)
        XCTAssertEqual(Decision.plan(.disconnect,target:mine,nearby:[],active:[mine]), .disconnect)
        XCTAssertEqual(Decision.plan(.disconnect,target:mine,nearby:[],active:[]), .already)
    }
    func testLANRestriction() {
        // Synthetic private network example, independent of the host.
        let single = LAN(interface:"en1",address:0xc0a80102,mask:0xffffff00)
        XCTAssertEqual(single?.ip,"192.168.1.2")
        XCTAssertEqual(single?.cidr,"192.168.1.0/24")
        XCTAssertEqual(LAN(interface:"en0",address:0xac100002,mask:0xffff0000)?.cidr,"172.16.0.0/16")
        XCTAssertEqual(LAN(interface:"en0",address:0x0a000203,mask:0xfffffe00)?.cidr,"10.0.2.0/23")
        for net: UInt32 in [0,0x08080808,0x7f000001,0x64400001,0xac200102,0xffffffff] {
            XCTAssertNil(LAN(interface:"en1",address:net,mask:0xffffff00))
        }
        for mask: UInt32 in [0,0xff000000,0xffffff01,0xffffffff] {
            XCTAssertNil(LAN(interface:"en0",address:0xc0a80102,mask:mask))
        }
        for ifname in ["utun0","awdl0","bridge0","lo0","en9"] {
            XCTAssertNil(LAN(interface:ifname,address:0x0a000001,mask:0xffffff00))
        }
    }
}
