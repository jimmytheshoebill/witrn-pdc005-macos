import Foundation
import IOKit.hid

/// USB access through macOS's own HID support; no driver is needed.
/// Create it, use it and close it on one thread.
public final class IOKitTransport: HIDTransport {
    public static let vendorID = 0x0716
    public static let productID = 0x5105

    private let device: IOHIDDevice
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Packet.size)
    private var reports: [[UInt8]] = []
    private var removed = false
    private var isOpen = false
    private let runLoop = CFRunLoopGetCurrent()!
    private static let mode = "pdc005.hid" as CFString

    private static func devices() -> [IOHIDDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: vendorID, kIOHIDProductIDKey: productID] as CFDictionary)
        return Array((IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? [])
    }

    /// IDs of the connected cables. A replugged cable gets a new ID.
    public static func connectedIDs() -> Set<UInt64> {
        Set(devices().map { d in
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(d), &id)
            return id
        })
    }

    /// Opens the only connected cable, for exclusive use.
    public init() throws {
        let found = Self.devices()
        guard let d = found.first else { throw CableError.noCable }
        guard found.count == 1 else { throw CableError.severalCables(found.count) }
        device = d
        let r = IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        guard r == kIOReturnSuccess else { throw CableError.openFailed(r) }
        isOpen = true
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(d, buffer, Packet.size, { context, result, _, _, _, bytes, count in
            guard let context, result == kIOReturnSuccess else { return }
            Unmanaged<IOKitTransport>.fromOpaque(context).takeUnretainedValue()
                .reports.append(Array(UnsafeBufferPointer(start: bytes, count: count)))
        }, me)
        IOHIDDeviceRegisterRemovalCallback(d, { context, _, _ in
            guard let context else { return }
            Unmanaged<IOKitTransport>.fromOpaque(context).takeUnretainedValue().removed = true
        }, me)
        IOHIDDeviceScheduleWithRunLoop(d, runLoop, Self.mode)
    }

    public func send(_ report: [UInt8]) throws {
        precondition(CFRunLoopGetCurrent() === runLoop, "used from another thread")
        guard isOpen, !removed else { throw CableError.disconnected }
        guard report.count == Packet.size else { throw CableError.badPacket("\(report.count) bytes to send") }
        let r = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, report, report.count)
        guard r == kIOReturnSuccess else { throw CableError.sendFailed(r) }
    }

    public func receive(timeout: TimeInterval) throws -> [UInt8]? {
        precondition(CFRunLoopGetCurrent() === runLoop, "used from another thread")
        let deadline = Date().addingTimeInterval(timeout)
        while reports.isEmpty {
            guard isOpen, !removed else { throw CableError.disconnected }
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            if CFRunLoopRunInMode(CFRunLoopMode(Self.mode), min(left, 0.05), true) == .finished { usleep(1000) }
        }
        return reports.removeFirst()
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        IOHIDDeviceRegisterInputReportCallback(device, buffer, Packet.size, nil, nil)
        IOHIDDeviceRegisterRemovalCallback(device, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, Self.mode)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    }

    deinit {
        close()
        buffer.deallocate()
    }
}

extension CableSession {
    /// Opens the connected cable, runs `work`, and always closes it.
    public static func withCable<T>(_ work: (CableSession) throws -> T) throws -> T {
        let transport = try IOKitTransport()
        defer { transport.close() }
        return try work(CableSession(transport: transport))
    }
}
