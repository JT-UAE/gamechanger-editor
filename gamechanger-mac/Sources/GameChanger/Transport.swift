// USB connection to the Game Changer through IOKit HID.
//
// UNVERIFIED: we believe the instrument is a USB HID device (64-byte reports
// on two interrupt endpoints; the Linux code it was reverse-engineered with
// detaches the kernel's HID driver). If it turns out not to be HID, connect()
// says so plainly instead of failing silently.

import Foundation
import IOKit
import IOKit.hid
import IOKit.usb
import GCCore

enum LogKind { case out, inbound, note, error }

@MainActor
final class HIDTransport {
    var onLog: (LogKind, String) -> Void = { _, _ in }
    var onDisconnect: () -> Void = {}

    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: GC.reportSize)
    private var pending: (expect: UInt8, token: Int, cont: CheckedContinuation<[UInt8], Error>)?
    private var token = 0
    private var tail: Task<Void, Never>?

    static let timeout: Duration = .milliseconds(1500)

    var isConnected: Bool { device != nil }

    deinit { inputBuffer.deallocate() }

    // MARK: connect / disconnect

    func connect() throws {
        if device != nil { return }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [kIOHIDVendorIDKey: GC.vendorID, kIOHIDProductIDKey: GC.productID]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let openResult = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            onLog(.note, String(format: "IOHIDManagerOpen returned 0x%08x", openResult))
        }
        let devices = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>) ?? []
        guard let dev = devices.first else {
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            if Self.rawUSBDevicePresent() {
                throw GCError.message("Found the Game Changer on USB, but macOS isn’t presenting it as a HID device, which this app needs. Please send the connection log to the developer.")
            }
            throw GCError.message("No Game Changer found. Plug it in with a USB cable (and make sure the battery isn’t flat), then try again.")
        }
        let r = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == kIOReturnSuccess else {
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            if r == kIOReturnNotPermitted {
                throw GCError.message("macOS didn’t allow this app to open the Game Changer. If System Settings › Privacy & Security › Input Monitoring lists Game Changer, turn it on and try again.")
            }
            throw GCError.message(String(format: "Could not open the Game Changer (IOKit error 0x%08x). Is another app (such as Chrome with the old Game Changer app) using it?", r))
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(dev, inputBuffer, GC.reportSize, { context, _, _, _, _, report, length in
            guard let context else { return }
            let me = Unmanaged<HIDTransport>.fromOpaque(context).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            MainActor.assumeIsolated { me.received(bytes) }
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, _ in
            guard let context else { return }
            let me = Unmanaged<HIDTransport>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { me.deviceRemoved() }
        }, ctx)
        manager = mgr
        device = dev
        let product = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String ?? "?"
        let outSize = IOHIDDeviceGetProperty(dev, kIOHIDMaxOutputReportSizeKey as CFString) as? Int ?? -1
        let inSize = IOHIDDeviceGetProperty(dev, kIOHIDMaxInputReportSizeKey as CFString) as? Int ?? -1
        onLog(.note, "Opened HID device “\(product)” (input report \(inSize) bytes, output report \(outSize) bytes)")
    }

    func disconnect() {
        failPending(GCError.message("Disconnected."))
        if let device { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        device = nil
        manager = nil
    }

    private func deviceRemoved() {
        onLog(.note, "The instrument was unplugged.")
        disconnect()
        onDisconnect()
    }

    /// Is a device with the Game Changer's ids on the USB bus at all?
    static func rawUSBDevicePresent() -> Bool {
        guard let match = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return false }
        match["idVendor"] = GC.vendorID
        match["idProduct"] = GC.productID
        let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
        defer { if service != 0 { IOObjectRelease(service) } }
        return service != 0
    }

    // MARK: requests

    /// Sends one request and waits for its reply (`cmd | 0x80`). Requests run
    /// one at a time. Returns the reply without its leading command byte.
    func request(_ cmd: GC.Command, _ payload: [UInt8] = []) async throws -> [UInt8] {
        let previous = tail
        let task = Task { @MainActor () -> [UInt8] in
            _ = await previous?.value
            return try await self.send(cmd, payload)
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    private func send(_ cmd: GC.Command, _ payload: [UInt8]) async throws -> [UInt8] {
        guard let device else { throw GCError.message("No instrument connected.") }
        let buf = GC.buildRequest(cmd, payload)
        token += 1
        let my = token
        return try await withCheckedThrowingContinuation { cont in
            pending = (cmd.rawValue | 0x80, my, cont)
            onLog(.out, Hex.string(Array(buf.prefix(24))) + "…")
            let r = buf.withUnsafeBufferPointer {
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, $0.baseAddress!, buf.count)
            }
            if r != kIOReturnSuccess {
                failPending(GCError.message(String(format: "Sending to the instrument failed (IOKit error 0x%08x).", r)))
                return
            }
            Task { @MainActor in
                try? await Task.sleep(for: Self.timeout)
                if let p = self.pending, p.token == my {
                    self.failPending(GCError.message(String(format: "The instrument didn’t answer request 0x%02x in time.", cmd.rawValue)))
                }
            }
        }
    }

    private func received(_ bytes: [UInt8]) {
        guard let first = bytes.first else { return }
        onLog(.inbound, Hex.string(Array(bytes.prefix(24))) + (bytes.count > 24 ? "…" : ""))
        guard let p = pending else { return }
        if first == p.expect {
            pending = nil
            p.cont.resume(returning: Array(bytes.dropFirst()))
        } else {
            onLog(.note, String(format: "Ignored an unexpected reply 0x%02x (waiting for 0x%02x)", first, p.expect))
        }
    }

    private func failPending(_ error: Error) {
        guard let p = pending else { return }
        pending = nil
        p.cont.resume(throwing: error)
    }
}
