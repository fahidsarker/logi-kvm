import AppKit
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
func option(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}

final class SceneModel: ObservableObject { @Published var scene: Scene? }
struct Root: View {
    @ObservedObject var model: SceneModel
    var body: some View {
        if let scene = model.scene { TimelineView(.animation) { Stage(scene: scene, now: $0.date) } }
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let watcher = LogWatcher(path: option("--log") ?? NSHomeDirectory() + "/Library/Logs/logi-kvm.log")
    let model = SceneModel()
    let settings = UserDefaults.standard
    var panel: NSPanel!
    var item: NSStatusItem!
    var hide: Timer?
    var fromRight: Bool { settings.string(forKey: "side") != "left" }

    func applicationDidFinishLaunching(_: Notification) {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: Root(model: model))

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = NSMenu()
        item.menu?.delegate = self
        watcher.onEvent = { [weak self] in self?.handle($0) }
        watcher.start()
        updateIcon()
        // The slot and startup lines don't produce events, so refresh the icon now and then.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.updateIcon() }
    }

    func handle(_ event: KVMEvent) {
        print("event \(event)")
        switch event {
        case .arrived(let k): arrive(k)
        case .left(let k, let slot): if let slot { leave(k, to: slot) }
        case .failed(let message): fail(message)
        }
        updateIcon()
    }

    func arrive(_ k: Kind) {
        let now = Date()
        if var s = model.scene, case .arrival = s.style, now < s.end {
            s.arrivals[k] = now  // second device joins the card already on screen
            s.end = now.addingTimeInterval(1.8)
            if k == .mouse { s.pointer = pointer() }
            show(s)
        } else {
            place()
            var s = Scene(style: .arrival, start: now, end: now.addingTimeInterval(2.4))
            s.arrivals[k] = now
            // The other one may already be here, for example if only the mouse was moved.
            for other in watcher.here where other != k { s.arrivals[other] = now }
            if k == .mouse { s.pointer = pointer() }
            show(s)
        }
    }

    func leave(_ k: Kind, to slot: Int) {
        let now = Date()
        if var s = model.scene, case .leaving = s.style, now.timeIntervalSince(s.start) < 0.7 {
            s.arrivals[k] = now
            show(s)
        } else {
            place()
            show(Scene(style: .leaving, start: now, end: now.addingTimeInterval(1.6), arrivals: [k: now], place: "Now on slot \(slot)"))
        }
    }

    func fail(_ message: String) {
        place()
        show(Scene(style: .failure(message), start: Date(), end: Date().addingTimeInterval(2.6)))
    }

    /// Cover the screen the pointer is on.
    func place() {
        let at = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(at, $0.frame, false) }) ?? NSScreen.main {
            panel.setFrame(screen.frame, display: true)
        }
    }
    func pointer() -> CGPoint {
        let at = NSEvent.mouseLocation
        return CGPoint(x: at.x - panel.frame.minX, y: panel.frame.maxY - at.y)
    }

    func show(_ scene: Scene) {
        var s = scene
        s.fromRight = fromRight
        s.calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if case .leaving = s.style {} else {
            s.place = Host.current().localizedName ?? "This Mac"
        }
        model.scene = s
        // Draw before opening the window. If macOS sees an empty transparent window it marks it
        // as not visible and ignores later drawing, so the card would never appear.
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
        panel.orderFrontRegardless()
        hide?.invalidate()
        let timer = Timer(timeInterval: s.end.timeIntervalSinceNow, repeats: false) { [weak self] _ in
            self?.model.scene = nil
            self?.panel.orderOut(nil)
        }
        RunLoop.main.add(timer, forMode: .common)  // also while a menu is open
        hide = timer
    }

    // MARK: Menu bar

    func updateIcon() {
        // Changed from outside by ./logi-kvm hide-statusbar-icon; the timer above picks it up.
        let visible = !settings.bool(forKey: "hideIcon")
        if item.isVisible != visible { item.isVisible = visible }
        let away = watcher.here.isEmpty
        let image = NSImage(systemSymbolName: away ? "arrow.left.arrow.right" : "computermouse.fill",
                            accessibilityDescription: away ? "Mouse and keyboard are away" : "Mouse or keyboard is here")
        image?.isTemplate = true
        item.button?.image = image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for k in Kind.allCases {
            menu.addItem(withTitle: "\(k.rawValue.capitalized): \(watcher.here.contains(k) ? "on this Mac" : "not on this Mac")", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        add(menu, "Switch to Other Mac", #selector(switchNow))
        add(menu, "Preview Arriving", #selector(preview))
        add(menu, "Preview Leaving", #selector(previewLeaving))
        menu.addItem(.separator())
        add(menu, "Other Mac Is on the Left", #selector(setLeft)).state = fromRight ? .off : .on
        add(menu, "Other Mac Is on the Right", #selector(setRight)).state = fromRight ? .on : .off
        menu.addItem(.separator())
        add(menu, "Quit logi-kvm-visuals", #selector(quit))
    }
    @discardableResult func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let i = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }
    @objc func switchNow() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kill", "USR1", "gui/\(getuid())/local.logi-kvm"]
        try? p.run()
    }
    @objc func preview() {
        place()
        let now = Date()
        var s = Scene(style: .arrival, start: now, end: now.addingTimeInterval(2.8))
        s.arrivals = [.mouse: now, .keyboard: now.addingTimeInterval(0.5)]
        s.pointer = pointer()
        show(s)
    }
    @objc func previewLeaving() {
        let target = watcher.slot == 1 ? 2 : 1
        model.scene = nil
        leave(.keyboard, to: target)
        leave(.mouse, to: target)
    }
    @objc func setLeft() { settings.set("left", forKey: "side"); preview() }
    @objc func setRight() { settings.set("right", forKey: "side"); preview() }
    @objc func quit() { NSApp.terminate(nil) }
}

/// Development aid: draw chosen moments to PNG files instead of running.
@available(macOS 13, *) @MainActor func renderFrames(to dir: String) {
    let zero = Date(timeIntervalSinceReferenceDate: 0)
    var a = Scene(style: .arrival, start: zero, end: zero.addingTimeInterval(2.6), arrivals: [.mouse: zero, .keyboard: zero.addingTimeInterval(0.5)])
    a.pointer = CGPoint(x: 260, y: 520); a.place = "Example Mac"
    var one = a; one.arrivals = [.mouse: zero]; one.fromRight = false
    var f = Scene(style: .failure("Keyboard didn't switch"), start: zero, end: zero.addingTimeInterval(2.6)); f.place = "Example Mac"
    let l = Scene(style: .leaving, start: zero, end: zero.addingTimeInterval(1.6), arrivals: [.keyboard: zero, .mouse: zero.addingTimeInterval(0.05)], place: "Now on slot 1")
    let shots: [(String, Scene, Double)] = [("1", a, 0.14), ("2", a, 0.26), ("3", a, 0.62), ("4", a, 1.5), ("5", one, 1.0), ("6", f, 1.0), ("7", l, 0.55), ("8", l, 0.98), ("9", l, 1.05)]
    for (name, scene, t) in shots {
        let r = ImageRenderer(content: Stage(scene: scene, now: zero.addingTimeInterval(t)).frame(width: 1100, height: 700).background(Color(white: 0.75)).clipped())
        if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png")) }
    }
}

if let dir = option("--render") {
    if #available(macOS 13, *) { MainActor.assumeIsolated { renderFrames(to: dir) } }
    exit(0)
}
let delegate = App()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
