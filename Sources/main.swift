import AppKit
import Carbon.HIToolbox
import IOKit
import IOKit.hid

setvbuf(stdout, nil, _IOLBF, 0)
var logInfo = stat()
if fstat(1, &logInfo) == 0 && logInfo.st_size > 5_000_000 { ftruncate(1, 0) }  // keep the debug log from growing forever
let clock = DateFormatter()
clock.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
func log(_ s: String) { print("\(clock.string(from: Date()))  \(s)") }

/// Control IDs of the MX Master buttons. "square" is the one behind the wheel.
let buttonIDs: [String: UInt16] = ["square": 0x00C4, "gesture": 0x00C3, "back": 0x0053, "forward": 0x0056]

final class KVM {
    struct Entry {
        let device: LogiDevice
        var target: Int?          // zero-based slot to send it to; nil until checked
        var armed = false
        var targetEmpty = false   // the device says nothing is paired there
    }

    let button: UInt16?   // nil: Options+ sends a shortcut and we leave the buttons alone
    var lastSwitch = Date.distantPast
    let watched: UInt16?   // only logged, to test a button's hardware
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    var entries: [IOHIDDevice: Entry] = [:]
    var pressed = false
    var pressCount = 0
    var knownTargets: [String: Int] = [:]   // by device name, so a reconnect is ready at once
    var queuedUntil = Date.distantPast      // a press that came before the devices were ready

    init(button: UInt16?, watched: UInt16?) { self.button = button; self.watched = watched }

    func start() -> Bool {
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerSetDeviceMatchingMultiple(manager, [
            [kIOHIDVendorIDKey: 0x046D, kIOHIDPrimaryUsagePageKey: 1, kIOHIDPrimaryUsageKey: 2, kIOHIDTransportKey: "Bluetooth Low Energy"],
            [kIOHIDVendorIDKey: 0x046D, kIOHIDPrimaryUsagePageKey: 1, kIOHIDPrimaryUsageKey: 6, kIOHIDTransportKey: "Bluetooth Low Energy"],
        ] as CFArray)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, dev in
            Unmanaged<KVM>.fromOpaque(ctx!).takeUnretainedValue().connected(dev)
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, dev in
            Unmanaged<KVM>.fromOpaque(ctx!).takeUnretainedValue().disconnected(dev)
        }, me)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let r = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if r != kIOReturnSuccess { log(String(format: "Could not open devices (0x%08x)", UInt32(bitPattern: r))) }
        // Options+ may reclaim the button when it reapplies its settings, so check now and then.
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in self.keepArmed() }
        return r == kIOReturnSuccess
    }

    private func connected(_ dev: IOHIDDevice) {
        guard entries[dev] == nil else { return }
        let d = LogiDevice(dev)
        entries[dev] = Entry(device: d, target: knownTargets[d.name])
        log("Connected: \(d.name)")
        if d.isMouse {
            pressed = false
            d.onEvent = { [weak self, weak d] feature, function, params in
                guard let self, let d, function == 0,
                      feature == d.knownIndex(of: LogiDevice.Feature.reprogControls) else { return }
                let held = stride(from: 0, to: 8, by: 2).map { UInt16(params[$0]) << 8 | UInt16(params[$0 + 1]) }.filter { $0 != 0 }
                log("Button event: " + (held.isEmpty ? "released" : held.map { String(format: "0x%04X", $0) }.joined(separator: " ")))
                if let button = self.button { self.buttonChanged(down: held.contains(button)) }
            }
        }
        prepare(dev, attempt: 1)
    }

    /// Switch on release so the other Mac never sees half a press, but don't depend on the release arriving.
    private func buttonChanged(down: Bool) {
        if down && !pressed {
            pressed = true
            pressCount += 1
            let press = pressCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
                if pressed && pressCount == press { pressed = false; switchAll(reason: "button held") }
            }
        } else if !down && pressed {
            pressed = false
            DispatchQueue.main.async { self.switchAll(reason: "button") }
        }
    }

    private func disconnected(_ dev: IOHIDDevice) {
        guard let e = entries.removeValue(forKey: dev) else { return }
        e.device.close()
        log("Disconnected: \(e.device.name)")
    }

    /// Read the slots ahead of time so a button press can act immediately.
    private func prepare(_ dev: IOHIDDevice, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 1 ? 0.05 : 0.3)) { [self] in
            guard let d = entries[dev]?.device else { return }
            // Claim the button first so an early press is not lost.
            if d.isMouse && entries[dev]?.armed == false { entries[dev]?.armed = arm(d, quiet: attempt < 20) }
            guard !d.isMouse || entries[dev]?.armed == true, let h = d.hosts() else {
                if attempt < 20 { prepare(dev, attempt: attempt + 1) }
                else { log("\(d.name): could not read slots: \(d.lastError)") }
                return
            }
            let target = h.current == 0 ? 1 : 0
            let paired = d.isPaired(slot: target)
            knownTargets[d.name] = target
            entries[dev]?.target = target
            entries[dev]?.targetEmpty = paired == false
            let state = paired.map { $0 ? "paired" : "EMPTY" } ?? "pairing unknown"
            log("\(d.name): on slot \(h.current + 1) of \(h.count); will switch to slot \(target + 1) (\(state)); attempt \(attempt)")
            if queuedUntil > Date() && entries.values.allSatisfy({ $0.target != nil }) { switchAll(reason: "earlier press") }
        }
    }

    @discardableResult
    private func arm(_ d: LogiDevice, quiet: Bool = false) -> Bool {
        guard let button else { return true }
        let ok = d.setDiverted(button, true)
        if ok, let watched { log("\(d.name): watching test button: \(d.setDiverted(watched, true) ? "yes" : "failed")") }
        if ok { log("\(d.name): switch button ready") }
        else if !quiet { log("\(d.name): could not claim the button: \(d.lastError)") }
        return ok
    }

    private func keepArmed() {
        guard let button else { return }
        for e in entries.values where e.device.isMouse && e.target != nil && !pressed {
            if e.device.isDiverted(button) == false || watched.map({ e.device.isDiverted($0) == false }) == true { log("Button was released by another app; reclaiming"); arm(e.device) }
        }
    }

    func switchAll(reason: String) {
        log("Switch requested (\(reason)); connected: \(entries.values.map { $0.device.name }.sorted().joined(separator: ", "))")
        guard Date().timeIntervalSince(lastSwitch) > 1 else { log("Ignored: repeat within 1 second"); return }
        queuedUntil = .distantPast
        if entries.values.contains(where: { $0.target == nil }) {
            log("Devices are still getting ready; switching as soon as they are")
            queuedUntil = Date().addingTimeInterval(5)
            return
        }
        if let bad = entries.values.first(where: { $0.targetEmpty }) {
            log("Not switching: \(bad.device.name) has no computer paired on slot \(bad.target! + 1)")
            return
        }
        lastSwitch = Date()
        // Keyboard first: once the mouse has gone there is no pointer here to retry with.
        for (dev, e) in entries.sorted(by: { !$0.value.device.isMouse && $1.value.device.isMouse }) {
            sendAway(dev, e, attempt: 1)
        }
    }

    /// Success shows up as a disconnect; if the device is still here a moment later, ask again.
    private func sendAway(_ dev: IOHIDDevice, _ e: Entry, attempt: Int) {
        guard let target = e.target else { log("\(e.device.name): not ready, skipped"); return }
        let ok = e.device.switchTo(slot: target)
        log("\(e.device.name): -> slot \(target + 1), attempt \(attempt)\(ok ? "" : ": \(e.device.lastError)")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
            guard entries[dev]?.device === e.device else { return }
            if attempt < 4 { sendAway(dev, e, attempt: attempt + 1) }
            else { log("\(e.device.name): did not switch") }
        }
    }

    func report() {
        for e in entries.values {
            guard let h = e.device.hosts() else { log("\(e.device.name): \(e.device.lastError)"); continue }
            let slots = (0..<h.count).map { s in "\(s + 1)=\(e.device.isPaired(slot: s).map { $0 ? "paired" : "empty" } ?? "?")" }
            log("\(e.device.name): current slot \(h.current + 1); \(slots.joined(separator: ", "))")
            guard e.device.isMouse else { continue }
            for b in e.device.buttons() {
                log(String(format: "  button 0x%04X", b.cid) + " divertable=\(b.divertable) flags=\(e.device.reportingFlags(b.cid).map { String(format: "0x%02X", $0) } ?? "?")")
            }
        }
    }

    func releaseButton() {
        guard let button else { return }
        for e in entries.values where e.device.isMouse {
            e.device.setDiverted(button, false)
            if let watched { e.device.setDiverted(watched, false) }
        }
    }
}

func option(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}
let buttonName = option("--button") ?? "shortcut"
let watchName = option("--watch")
let button = buttonIDs[buttonName]
guard button != nil || buttonName == "shortcut" else { log("Unknown button '\(buttonName)'"); exit(2) }
log("logi-kvm starting (button: \(buttonName)\(watchName.map { ", testing: \($0)" } ?? ""))")

if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
    log("Waiting for permission: System Settings > Privacy & Security > Input Monitoring > LogiKVM")
    IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    sleep(15)
    exit(0)  // a running app may not see a new grant; launchd starts us again to recheck
}

let kvm = KVM(button: button, watched: watchName.flatMap { buttonIDs[$0] })
guard kvm.start() else { sleep(5); exit(1) }

// Control signals, sent by ./logi-kvm
func onSignal(_ s: Int32, _ action: @escaping () -> Void) -> DispatchSourceSignal {
    signal(s, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
    src.setEventHandler(handler: action)
    src.resume()
    return src
}
let signals = [
    onSignal(SIGUSR1) { kvm.switchAll(reason: "command") },
    onSignal(SIGUSR2) { kvm.report() },
    onSignal(SIGTERM) { kvm.releaseButton(); exit(0) },
]

// Global shortcuts: Options+ sends one when the mouse button is clicked.
let hotKeyNames: [UInt32: String] = [1: "F19", 2: "Ctrl+Option+Cmd+K"]
var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
    var id = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                      MemoryLayout<EventHotKeyID>.size, nil, &id)
    let name = hotKeyNames[id.id] ?? "?"
    log("Shortcut received: \(name)")
    // Give the click a moment to finish so the button isn't released on the other Mac.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { kvm.switchAll(reason: "shortcut \(name)") }
    return noErr
}, 1, &spec, nil, nil)
var hotKeys: [EventHotKeyRef?] = [nil, nil]
for (i, key) in [(kVK_F19, 0), (kVK_ANSI_K, controlKey | optionKey | cmdKey)].enumerated() {
    let r = RegisterEventHotKey(UInt32(key.0), UInt32(key.1), EventHotKeyID(signature: 0x4C4B564D, id: UInt32(i + 1)),
                                GetApplicationEventTarget(), 0, &hotKeys[i])
    log("Shortcut \(hotKeyNames[UInt32(i + 1)]!): \(r == noErr ? "listening" : "failed (\(r))")")
}

// Keep macOS from slowing us down in the background.
let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Listening for the switch button")
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
