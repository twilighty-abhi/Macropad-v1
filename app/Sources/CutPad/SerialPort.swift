// Raw serial port access (same approach as companion/main.swift, which is tested on the pad).
import Foundation
import IOKit
import IOKit.serial

enum SerialPort {
    /// Callout path (/dev/cu.*) of the CircuitPython data CDC port, found by its USB
    /// interface string ("CircuitPython CDC2 data").
    static func findPadPort() -> String? {
        guard let match = IOServiceMatching(kIOSerialBSDServiceValue) else { return nil }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var service = IOIteratorNext(iter)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iter) }
            let usbName = IORegistryEntrySearchCFProperty(
                service, kIOServicePlane, "kUSBString" as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String
            guard let name = usbName, name.contains("CircuitPython CDC2") else { continue }
            if let path = IORegistryEntryCreateCFProperty(
                service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String {
                return path
            }
        }
        return nil
    }

    /// Opens a tty raw and non-blocking. Returns the fd or an errno description.
    static func openRaw(_ path: String) -> Result<Int32, SerialError> {
        let f = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard f >= 0 else { return .failure(SerialError(message: "open \(path): \(String(cString: strerror(errno)))")) }
        var t = termios()
        if tcgetattr(f, &t) == 0 {
            cfmakeraw(&t)
            t.c_cflag |= tcflag_t(CLOCAL | CREAD)
            tcsetattr(f, TCSANOW, &t)
        }
        return .success(f)
    }
}

struct SerialError: Error { let message: String }
