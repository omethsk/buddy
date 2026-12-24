import Foundation
import IOKit

/// Reads the SMC's "PSTR" key: total system power in watts, refreshed about once a second
/// (the battery's own figures only update every several seconds).
final class SMCPower {
    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    // Explicit padding keeps the C layout (Swift would otherwise pack the next fields into it).
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0; var pad: (UInt8, UInt8, UInt8) = (0, 0, 0) }
    private struct Param {
        var key: UInt32 = 0
        var version = Version()
        var limit = PLimit()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private var conn: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
    }

    deinit { IOServiceClose(conn) }

    private func call(_ input: inout Param) -> Bool {
        var output = Param()
        var size = MemoryLayout<Param>.stride
        let ok = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<Param>.stride, &output, &size) == KERN_SUCCESS
        input = output
        return ok && output.result == 0
    }

    /// System power in watts, or nil when the key isn't available.
    func systemWatts() -> Double? {
        let key = "PSTR".utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var info = Param(); info.key = key; info.command = 9
        guard call(&info), info.keyInfo.dataSize == 4 else { return nil }
        var read = Param(); read.key = key; read.keyInfo.dataSize = 4; read.command = 5
        guard call(&read) else { return nil }
        let watts = Double(withUnsafeBytes(of: read.bytes) { $0.load(as: Float.self) })
        return watts.isFinite && watts > 0 && watts < 1000 ? watts : nil
    }
}
