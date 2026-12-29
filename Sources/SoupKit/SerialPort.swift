import Foundation
import IOKit
import IOKit.serial

public enum SoupError: Error, LocalizedError, Equatable {
    case disconnected, timeout, busy(String), io(String), device(String), damaged(String), unsupported(String)
    public var errorDescription: String? {
        switch self {
        case .disconnected: "The board was unplugged"
        case .timeout: "The board stopped answering"
        case .busy(let p): "Another program is using it. If that’s a browser tab, disconnect the board there."
        case .io(let s), .device(let s), .damaged(let s): s
        case .unsupported(let s): "This firmware does not support \(s)"
        }
    }
}

/// Byte transport, so the protocol can be tested without a board.
public protocol Link: AnyObject {
    /// Waits up to `timeout` seconds. Returns an empty array when nothing arrived.
    func receive(timeout: Double) throws -> [UInt8]
    func send(_ bytes: [UInt8]) throws
    func close()
}

/// A serial port in plain raw mode.
/// PARMRK must stay off: macOS loses data containing 0xFF when it is on, which is what breaks this board in Chrome.
public final class SerialPort: BoardLink {
    private var fd: Int32
    private var chunk = [UInt8](repeating: 0, count: 1 << 16)

    public init(path: String) throws {
        fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw errno == EBUSY ? SoupError.busy(path) : SoupError.io("\(path): \(String(cString: strerror(errno)))") }
        guard ioctl(fd, TIOCEXCL) == 0 else { let e = errno; Darwin.close(fd); fd = -1; throw SoupError.io(String(cString: strerror(e))) }
        var t = termios(); tcgetattr(fd, &t); cfmakeraw(&t)
        t.c_iflag = 0
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        withUnsafeMutableBytes(of: &t.c_cc) { $0[Int(VMIN)] = 1; $0[Int(VTIME)] = 0 }
        guard tcsetattr(fd, TCSANOW, &t) == 0 else { let e = errno; Darwin.close(fd); fd = -1; throw SoupError.io(String(cString: strerror(e))) }
        tcflush(fd, TCIOFLUSH)
    }
    deinit { close() }
    public func close() { if fd >= 0 { _ = ioctl(fd, TIOCNXCL); Darwin.close(fd); fd = -1 } }

    public func lines(dtr: Bool, rts: Bool) throws {
        var on = Int32((dtr ? TIOCM_DTR : 0) | (rts ? TIOCM_RTS : 0))
        guard fd >= 0, ioctl(fd, 0x8004_746D, &on) == 0 else { throw SoupError.disconnected }   // TIOCMSET
    }
    public func receive(timeout: Double) throws -> [UInt8] {
        guard fd >= 0 else { throw SoupError.disconnected }
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let r = poll(&p, 1, Int32(max(0, timeout) * 1000))
        if r < 0 { if errno == EINTR { return [] }; throw SoupError.disconnected }
        if r == 0 { return [] }
        let n = read(fd, &chunk, chunk.count)
        if n > 0 { return Array(chunk[0..<n]) }
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return [] }
        throw SoupError.disconnected
    }
    public func send(_ bytes: [UInt8]) throws {
        var o = 0; let end = Date().addingTimeInterval(2)
        while o < bytes.count {
            guard fd >= 0 else { throw SoupError.disconnected }
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + o, bytes.count - o) }
            if n > 0 { o += n; continue }
            guard errno == EAGAIN || errno == EINTR else { throw SoupError.disconnected }
            if Date() > end { throw SoupError.timeout }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0); _ = poll(&p, 1, 50)
        }
    }

    /// Callout paths of Espressif boards on native USB (VID 303A).
    public static func boards() -> [String] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [String] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let vid = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "idVendor" as CFString, kCFAllocatorDefault,
                                                      IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? Int
            guard vid == 0x303A, let path = IORegistryEntryCreateCFProperty(s, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else { continue }
            out.append(path)
        }
        return out.sorted()
    }
}
