// CoreMediaIO helpers: list video devices and read kCMIODevicePropertyDeviceIsRunningSomewhere.
import CoreMediaIO
import Foundation

enum CameraDevices {
    static let system = CMIOObjectID(kCMIOObjectSystemObject)

    static func addr(_ sel: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(sel),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static var devicesAddr: CMIOObjectPropertyAddress { addr(kCMIOHardwarePropertyDevices) }
    static var runningAddr: CMIOObjectPropertyAddress { addr(kCMIODevicePropertyDeviceIsRunningSomewhere) }

    static func devices() -> [CMIOObjectID] {
        var a = devicesAddr
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<CMIOObjectID>.size
        guard count > 0 else { return [] }   // (an empty array has no baseAddress)
        size = UInt32(count * MemoryLayout<CMIOObjectID>.size)
        var ids = [CMIOObjectID](repeating: 0, count: count)
        var used: UInt32 = 0
        let st = ids.withUnsafeMutableBytes { buf in
            CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, buf.baseAddress!)
        }
        guard st == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    static func isRunningSomewhere(_ dev: CMIOObjectID) -> Bool {
        var a = runningAddr
        guard CMIOObjectHasProperty(dev, &a) else { return false }
        var v: UInt32 = 0
        var used: UInt32 = 0
        let st = CMIOObjectGetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &v)
        return st == noErr && v != 0
    }

    static func anyRunning() -> Bool { devices().contains { isRunningSomewhere($0) } }
}
