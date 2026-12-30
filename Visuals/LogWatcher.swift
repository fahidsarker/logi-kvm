import Foundation

enum Kind: String, CaseIterable { case mouse, keyboard }

enum KVMEvent: Equatable {
    case arrived(Kind)
    case left(Kind, toSlot: Int?)   // no slot: it slept, was turned off, or was moved by its own button
    case failed(String)
}

/// Follows LogiKVM's log. Reading the log keeps this app separate, so changing the
/// visuals never disturbs the switching app or its Input Monitoring permission.
final class LogWatcher {
    private let path: String
    private var offset: UInt64 = 0
    private var partial = Data()
    private var started = Date.distantPast
    private var timer: Timer?
    // On a Mac set to 12-hour time, LogiKVM's log says "8:04:35.222 PM" instead of "20:04:35.222".
    private let stamp24 = LogWatcher.formatter("yyyy-MM-dd HH:mm:ss.SSS")
    private let stamp12 = LogWatcher.formatter("yyyy-MM-dd h:mm:ss.SSS a")
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    private(set) var here: Set<Kind> = []
    private(set) var slot: Int?
    private var sent: [Kind: (slot: Int, time: Date)] = [:]
    var onEvent: ((KVMEvent) -> Void)?

    init(path: String) { self.path = path }

    func start() {
        read(silent: true)  // learn the current state without replaying old animations
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.read(silent: false) }
        t.tolerance = 0.03
        RunLoop.main.add(t, forMode: .common)  // also while a menu is open
        timer = t
    }

    private func read(silent: Bool) {
        var info = stat()
        guard stat(path, &info) == 0 else { return }
        let size = UInt64(info.st_size)
        if size < offset { offset = 0; partial = Data() }  // the log was cleared
        guard size > offset, let file = FileHandle(forReadingAtPath: path) else { return }
        defer { try? file.close() }
        try? file.seek(toOffset: offset)
        guard let data = try? file.readToEnd() else { return }
        offset += UInt64(data.count)
        partial.append(data)
        while let end = partial.firstIndex(of: 0x0A) {
            let line = String(decoding: partial[partial.startIndex..<end], as: UTF8.self)
            partial = Data(partial[partial.index(after: end)...])
            parse(line, silent: silent)
        }
    }

    private func kind(_ name: String) -> Kind { name.localizedCaseInsensitiveContains("key") ? .keyboard : .mouse }

    private func parse(_ line: String, silent: Bool) {
        // The time's length varies, so split at the two spaces after it.
        guard let gap = line.range(of: "  ") else { return }
        let when = line[..<gap.lowerBound].replacingOccurrences(of: "\u{202F}", with: " ")  // some macOS versions put this before AM/PM
        // Other languages write AM/PM differently. Lines are read as they are written, so now is close enough.
        let time = (when.hasSuffix("M") ? stamp12 : stamp24).date(from: when) ?? Date()
        let text = String(line[gap.upperBound...])
        if text.hasPrefix("raw ") { return }
        func emit(_ e: KVMEvent) { if !silent { onEvent?(e) } }

        if text.hasPrefix("logi-kvm starting") {
            started = time
            here = []
        } else if text.hasPrefix("Connected: ") {
            let k = kind(text)
            here.insert(k)
            // Devices that were already here when the app started did not just arrive.
            if time.timeIntervalSince(started) > 3 { emit(.arrived(k)) }
        } else if text.hasPrefix("Disconnected: ") {
            let k = kind(text)
            here.remove(k)
            let order = sent.removeValue(forKey: k).flatMap { time.timeIntervalSince($0.time) < 8 ? $0.slot : nil }
            emit(.left(k, toSlot: order))
        } else if let r = text.range(of: ": -> slot ") {
            if let n = Int(text[r.upperBound...].prefix(1)) { sent[kind(text)] = (n, time) }
        } else if let r = text.range(of: ": on slot ") {
            slot = Int(text[r.upperBound...].prefix(1))
        } else if text.hasSuffix(": did not switch") {
            emit(.failed(kind(text) == .mouse ? "Mouse didn't switch" : "Keyboard didn't switch"))
        } else if text.hasPrefix("Not switching:") {
            emit(.failed("No Mac is paired on that slot"))
        }
    }
}
