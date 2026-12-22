import AppKit
import AVFoundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = NotchController()
    func applicationDidFinishLaunching(_: Notification) {
        // `--pin <tab name>` keeps the panel open; handy while working on the design.
        let a = CommandLine.arguments
        let pin = a.firstIndex(of: "--pin").flatMap { a.indices.contains($0 + 1) ? Tab(rawValue: a[$0 + 1]) : nil }
        // Never shown, but text fields need it for copy and paste.
        let menu = NSMenu(), item = NSMenuItem(), edit = NSMenu(title: "Edit")
        for (t, sel, k) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"), ("Undo", "undo:", "z")] {
            edit.addItem(withTitle: t, action: Selector((sel)), keyEquivalent: k)
        }
        item.submenu = edit; menu.addItem(item); NSApp.mainMenu = menu
        controller.start(pin: pin)
        if a.contains("--settings") { SettingsWindow.show(controller.model) }
        // `--claude-hook on|off` does the same as the switch in Settings, then quits.
        if let i = a.firstIndex(of: "--claude-hook"), a.indices.contains(i + 1) {
            let h = controller.model.approvals
            if h.isInstalled != (a[i + 1] == "on") { h.setInstalled(a[i + 1] == "on") }
            print(h.problem ?? "Claude hook installed: \(h.isInstalled)")
            exit(h.problem == nil ? 0 : 1)
        }
        // `--type "text"` pastes into the app in front, like dictation does, then quits.
        if let i = a.firstIndex(of: "--type"), a.indices.contains(i + 1) {
            Task { await controller.model.dictation.insert(a[i + 1]); NSApp.terminate(nil) }
        }
        // `--dictate-file speech.aiff` runs a whole dictation from a recording, then quits.
        if let i = a.firstIndex(of: "--dictate-file"), a.indices.contains(i + 1) {
            let d = controller.model.dictation
            d.testFile = URL(fileURLWithPath: a[i + 1])
            let length = (try? AVAudioFile(forReading: d.testFile!)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
            d.start(a.firstIndex(of: "--mode").flatMap { Dictation.Mode(rawValue: a[$0 + 1]) } ?? .type)
            Task {
                try? await Task.sleep(for: .seconds(length + 1)); d.stop()
                try? await Task.sleep(for: .seconds(a.contains("--stay") ? 25 : 9)); NSApp.terminate(nil)
            }
        }
        // `--timer 0.1` starts a timer of that many minutes.
        if let i = a.firstIndex(of: "--timer"), a.indices.contains(i + 1), let m = Double(a[i + 1]) {
            controller.model.timer.start(minutes: m)
        }
    }
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool { controller.model.open(); return false }
    func applicationWillTerminate(_: Notification) { controller.model.media.stop() }
}

// `--polish "some text"` prints the cleaned-up version and quits.
if let i = CommandLine.arguments.firstIndex(of: "--polish"), CommandLine.arguments.indices.contains(i + 1) {
    let text = CommandLine.arguments[i + 1], place = CommandLine.arguments.indices.contains(i + 2) ? CommandLine.arguments[i + 2] : ""
    let names = (UserDefaults.standard.string(forKey: "words") ?? "").split(separator: "\n").map(String.init)
    Task.detached {
        print(await Haiku("polish-prompt")?.polish(text, place: place, names: names) ?? "(no result)")
        exit(0)
    }
    dispatchMain()
}

// `--drag x1,y1,x2,y2[,hoverX,hoverY]` performs a real mouse drag, for testing the shelf. Origin is the top left of the screen.
if let i = CommandLine.arguments.firstIndex(of: "--drag"), CommandLine.arguments.indices.contains(i + 1) {
    let v = CommandLine.arguments[i + 1].split(separator: ",").compactMap { Double($0) }
    let home = CGEvent(source: nil)?.location ?? .zero
    func mouse(_ t: CGEventType, _ x: Double, _ y: Double) {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(18_000)
    }
    // An optional third point is hovered first, to open the panel.
    if v.count == 6 { for k in 0..<45 { mouse(.mouseMoved, v[4] + Double(k % 2), v[5]) } }
    for k in 0..<20 { mouse(.mouseMoved, v[0] + Double(k % 2), v[1]) }
    mouse(.leftMouseDown, v[0], v[1]); usleep(120_000)
    for s in 1...45 { let f = Double(s) / 45; mouse(.leftMouseDragged, v[0] + (v[2] - v[0]) * f, v[1] + (v[3] - v[1]) * f) }
    for k in 0..<30 { mouse(.leftMouseDragged, v[2] + Double(k % 2), v[3]) }
    mouse(.leftMouseUp, v[2], v[3]); usleep(200_000)
    mouse(.mouseMoved, home.x, home.y)
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
