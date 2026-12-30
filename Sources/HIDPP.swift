import Foundation
import IOKit
import IOKit.hid

/// One Logitech device connected over Bluetooth LE, spoken to with HID++ 2.0 long reports.
final class LogiDevice {
    static let reportID: UInt8 = 0x11
    static let reportLength = 20
    static let deviceIndex: UInt8 = 0xFF  // "the device itself" for direct Bluetooth connections
    static let softwareID: UInt8 = 0x0B   // tags our requests so we ignore replies meant for Options+

    enum Feature {
        static let changeHost: UInt16 = 0x1814
        static let hostsInfo: UInt16 = 0x1815
        static let reprogControls: UInt16 = 0x1B04
    }

    let device: IOHIDDevice
    let name: String
    let isMouse: Bool
    /// Called with (feature index, function, params) for unsolicited notifications.
    var onEvent: ((UInt8, UInt8, [UInt8]) -> Void)?

    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var waiting: (feature: UInt8, function: UInt8)?
    private var reply: [UInt8]?
    private var replyError: UInt8?
    /// Where features live never changes for a model, so remember it across reconnects.
    private static var knownFeatures: [String: [UInt16: UInt8]] = [:]
    /// Lookup without talking to the device; safe inside callbacks.
    func knownIndex(of feature: UInt16) -> UInt8? { Self.knownFeatures[name]?[feature] }
    private(set) var lastError = ""

    init(_ device: IOHIDDevice) {
        self.device = device
        name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Logitech device"
        isMouse = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int == kHIDUsage_GD_Mouse
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { ctx, _, _, _, id, report, length in
            guard let ctx else { return }
            let me = Unmanaged<LogiDevice>.fromOpaque(ctx).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            if me.isMouse { me.trace(id, bytes) }
            if id == UInt32(LogiDevice.reportID) { me.received(bytes) }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Raw log for debugging. Mouse only: keyboard reports would contain what is typed.
    private var lastButtons: UInt8 = 0
    private func trace(_ id: UInt32, _ r: [UInt8]) {
        if id == UInt32(Self.reportID) {
            // Skip the flood of pointer-movement notifications (button feature, event 1).
            if r.count > 3, r[2] == knownIndex(of: Feature.reprogControls), r[3] == 0x10 { return }
            log("raw hid++ " + r.prefix(12).map { String(format: "%02x", $0) }.joined(separator: " "))
        } else if r.count > 1, r[1] != lastButtons {
            lastButtons = r[1]
            log(String(format: "raw report %02x buttons=%02x", id, r[1]))
        }
    }

    /// Detach callbacks before the object goes away.
    func close() {
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, nil, nil)
        onEvent = nil
    }

    deinit { buffer.deallocate() }

    private func received(_ r: [UInt8]) {
        guard r.count >= 7, r[0] == Self.reportID else { return }
        if let w = waiting {
            let tag = w.function << 4 | Self.softwareID
            if r[2] == w.feature && r[3] == tag { reply = Array(r[4...]); return }
            if r[2] == 0xFF && r[3] == w.feature && r[4] == tag { replyError = r[5]; return }
        }
        if r[3] & 0x0F == 0 && r[2] != 0xFF { onEvent?(r[2], r[3] >> 4, Array(r[4...])) }
    }

    @discardableResult
    func send(_ feature: UInt8, _ function: UInt8, _ params: [UInt8] = []) -> Bool {
        var r = [Self.reportID, Self.deviceIndex, feature, function << 4 | Self.softwareID] + params
        r += [UInt8](repeating: 0, count: Self.reportLength - r.count)
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(Self.reportID), r, r.count)
        if result != kIOReturnSuccess { lastError = String(format: "send failed (0x%08x)", UInt32(bitPattern: result)) }
        return result == kIOReturnSuccess
    }

    func request(_ feature: UInt8, _ function: UInt8, _ params: [UInt8] = [], timeout: Double = 0.6) -> [UInt8]? {
        guard waiting == nil else { lastError = "busy"; return nil }
        waiting = (feature, function); reply = nil; replyError = nil
        defer { waiting = nil }
        guard send(feature, function, params) else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while reply == nil && replyError == nil && Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, true)
        }
        if let e = replyError { lastError = "device error \(e)" } else if reply == nil { lastError = "no reply" }
        return reply
    }

    /// Looks up where a feature lives on this device; nil if unsupported or unreachable.
    func index(of feature: UInt16) -> UInt8? {
        if let known = knownIndex(of: feature) { return known }
        guard let r = request(0, 0, [UInt8(feature >> 8), UInt8(feature & 0xFF)]) else { return nil }
        guard r[0] != 0 else { lastError = "not supported"; return nil }
        Self.knownFeatures[name, default: [:]][feature] = r[0]
        return r[0]
    }
}

extension LogiDevice {
    /// (number of Easy-Switch slots, slot in use now), zero-based.
    func hosts() -> (count: Int, current: Int)? {
        guard let f = index(of: Feature.changeHost), let r = request(f, 0) else { return nil }
        return (Int(r[0]), Int(r[1]))
    }

    /// Whether a slot has a computer paired; nil if the device can't say.
    func isPaired(slot: Int) -> Bool? {
        guard let f = index(of: Feature.hostsInfo), let r = request(f, 1, [UInt8(slot)]) else { return nil }
        return r[1] == 1
    }

    /// Every reprogrammable button: control ID and whether it can be diverted to software.
    func buttons() -> [(cid: UInt16, divertable: Bool)] {
        guard let f = index(of: Feature.reprogControls), let n = request(f, 0) else { return [] }
        return (0..<n[0]).compactMap { i in
            request(f, 1, [i]).map { (UInt16($0[0]) << 8 | UInt16($0[1]), $0[4] & 0x20 != 0) }
        }
    }

    func isDiverted(_ cid: UInt16) -> Bool? { reportingFlags(cid).map { $0 & 0x01 != 0 } }

    func reportingFlags(_ cid: UInt16) -> UInt8? {
        guard let f = index(of: Feature.reprogControls),
              let r = request(f, 2, [UInt8(cid >> 8), UInt8(cid & 0xFF)]) else { return nil }
        return r[2]
    }

    /// Ask the mouse to report this button to software (or stop). Temporary: resets when the mouse reconnects.
    @discardableResult
    func setDiverted(_ cid: UInt16, _ on: Bool) -> Bool {
        guard let f = index(of: Feature.reprogControls) else { return false }
        return request(f, 3, [UInt8(cid >> 8), UInt8(cid & 0xFF), on ? 0x03 : 0x02]) != nil
    }

    /// Move this device to another Easy-Switch slot (zero-based). The device disconnects, so there is no reply.
    @discardableResult
    func switchTo(slot: Int) -> Bool {
        guard let f = index(of: Feature.changeHost) else { return false }
        return send(f, 1, [UInt8(slot)])
    }
}
