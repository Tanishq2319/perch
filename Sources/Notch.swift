import AppKit
import SwiftUI
import Combine

enum Tab: String, CaseIterable {
    case home, claude, today, notes, clips, shelf, timer, mirror, stats, alerts, answer
    static let left: [Tab] = [.home, .claude, .today, .notes, .clips], right: [Tab] = [.shelf, .timer, .mirror, .stats, .alerts]
    var icon: String {
        switch self {
        case .home: "music.note"
        case .claude: "sparkle"
        case .today: "calendar"
        case .mirror: "person.crop.square"
        case .notes: "note.text"
        case .clips: "doc.on.clipboard"
        case .alerts: "bell.fill"
        case .answer: "sparkles"
        case .shelf: "tray.full.fill"
        case .timer: "timer"
        case .stats: "gauge.with.dots.needle.50percent"
        }
    }
    var name: String {
        switch self { case .home: "Now playing"; case .claude: "Claude Code"; case .today: "Today"; case .mirror: "Mirror"; case .notes: "Notes"; case .clips: "Clipboard"; case .alerts: "Alerts"; case .answer: "Answer"; case .shelf: "Shelf"; case .timer: "Timer"; case .stats: "System" }
    }
}

enum Toast: Equatable {
    case power, timerDone, claudeDone(String), claudeWaiting(String)
    case message(String, String, String)   // icon, left, right
    case level(String, Double)
}

@MainActor
final class NotchModel: ObservableObject {
    @Published var isOpen = false
    @Published var tab: Tab = .home
    @Published var toast: Toast?
    @Published var isDropTarget = false
    @Published var notch = CGSize(width: 185, height: 32)

    let media = Media(), shelf = Shelf(), timer = FocusTimer(), battery = Battery(), stats = Stats()
    let claude = ClaudeSessions(), agenda = Agenda(), dictation = Dictation()
    let approvals = Approvals(), clips = ClipboardHistory(), notes = Notes(), answers = Answers()
    let meeting = Meeting(), alerts = Alerts(), keys = MediaKeys(), headphones = Headphones()
    @Published var wantsKeyboard = false
    @Published private var idle = false
    private var bag = Set<AnyCancellable>()
    private var toastWork: DispatchWorkItem?

    static let openSize = CGSize(width: 720, height: 196)
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.76)

    init() {
        // The outline depends on these, so forward their changes.
        media.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        timer.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        battery.onPlugChange = { [weak self] in self?.show(.power, for: 3) }
        shelf.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        claude.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        dictation.$phase.removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        claude.onChange = { [weak self] in self?.show($0, for: 4) }
        agenda.onSoon = { [weak self] in self?.show($0, for: 8) }
        for o in [approvals.objectWillChange, meeting.objectWillChange, alerts.objectWillChange, Prefs.shared.objectWillChange] {
            o.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        }
        media.$isPlaying.combineLatest(Prefs.shared.objectWillChange.prepend(())).receive(on: RunLoop.main)
            .sink { [weak self] _ in RealBars.shared.update(playing: self?.media.isPlaying ?? false) }.store(in: &bag)
        approvals.isWaiting = { [weak self] id in self?.claude.sessions.contains { $0.id == id && $0.state == .waiting } ?? false }
        dictation.holdClipboard = { [weak self] in self?.clips.paused = $0 }
        dictation.whenTrusted = { [weak self] in self?.keys.start() }
        dictation.onNote = { [weak self] in self?.notes.add($0); self?.show(.message("note.text", "Note saved", String($0.prefix(18))), for: 3) }
        dictation.onAsk = { [weak self] in self?.ask($0) }
        keys.show = { [weak self] in self?.show($0, for: 1.4) }
        headphones.show = { [weak self] in self?.show($0, for: 4) }
        alerts.show = { [weak self] in self?.show($0, for: 8) }
        meeting.show = { [weak self] in self?.show($0, for: 4) }
        meeting.present = { [weak self] title, file, text in
            guard let self else { return }
            answers.question = title; answers.file = file; answers.text = text ?? ""; answers.busy = text == nil
            present(.answer)
        }
        dictation.onToast = { [weak self] in self?.show($0, for: 4) }
        timer.onFinish = { [weak self] in self?.show(.timerDone, for: 6) }
    }

    var isDictating: Bool { dictation.phase != .idle }
    func startServices() {
        media.start(); battery.start(); claude.start(); agenda.start(); approvals.start()
        clips.start(); headphones.start(); alerts.start(); dictation.install()
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let quiet = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 180
                if let self, self.idle != quiet { self.idle = quiet }
            }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
    }

    private func ask(_ q: String) {
        answers.question = q; answers.text = ""; answers.file = nil; answers.busy = true
        present(.answer)
        Task {
            let a = await Haiku("ask-prompt", webSearch: true)?.send(q, timeout: 45)
            guard answers.question == q else { return }
            answers.text = a ?? Haiku.problem ?? "Couldn’t get an answer. Check your connection and try again."
            answers.busy = false
        }
    }

    var mood: Pet.Mood {
        if battery.isPresent, !battery.isPlugged, battery.level <= 10 { return .panic }
        if media.isPlaying { return .dance }
        if !claude.working.isEmpty { return .work }
        return idle ? .sleep : .awake
    }

    /// Opens by itself, and stays until the pointer has been over it or it is closed.
    var onPresent: () -> Void = {}
    func present(_ t: Tab) { open(t); tab = t; onPresent() }

    var hasWings: Bool { Prefs.shared.pet || meeting.startedAt != nil || !alerts.down.isEmpty || media.isPlaying || timer.isActive || !claude.waiting.isEmpty || !claude.working.isEmpty || !shelf.files.isEmpty }
    var ear: CGFloat { isOpen || isDictating ? 14 : (toast != nil || hasWings) ? 6 : 0 }
    var corner: CGFloat { isOpen || isDictating ? 26 : 11 }

    /// Outline size, ears included.
    var size: CGSize {
        if isOpen { return Self.openSize }
        if isDictating { return CGSize(width: 500, height: notch.height + 62) }
        if toast != nil { return CGSize(width: notch.width + 250, height: notch.height) }
        if hasWings { return CGSize(width: notch.width + (timer.isActive || !claude.waiting.isEmpty || meeting.startedAt != nil ? 124 : 88) + (Prefs.shared.pet ? 44 : 0), height: notch.height) }
        return notch
    }

    func show(_ t: Toast, for seconds: Double) {
        toastWork?.cancel()
        withAnimation(Self.spring) { toast = t }
        let w = DispatchWorkItem { [weak self] in withAnimation(Self.spring) { self?.toast = nil } }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func open(_ t: Tab? = nil) {
        if let t { tab = t }
        else if !claude.waiting.isEmpty { tab = .claude }
        else if !isOpen, tab == .home, !shelf.files.isEmpty, !media.isPlaying { tab = .shelf }
        guard !isOpen else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(Self.spring) { isOpen = true; toast = nil }
    }
    func close() {
        guard isOpen else { return }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) { isOpen = false }
        // Hovering later should not switch the camera on by surprise.
        wantsKeyboard = false
        if tab == .mirror || tab == .answer { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if !self.isOpen { self.tab = .home } } }
    }
}

final class NotchPanel: NSPanel {
    // Only while a note is being typed. Otherwise typing and dictation must keep going to the app underneath.
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    // Stop AppKit from nudging the window below the menu bar.
    override func constrainFrameRect(_ r: NSRect, to _: NSScreen?) -> NSRect { r }
}

@MainActor
final class NotchController {
    let model = NotchModel()
    private var panel: NotchPanel!, catcher: NSPanel!
    private var top = CGPoint.zero           // centre of the notch's top edge, screen coordinates
    private var monitors: [Any] = []
    private var poll: Timer?
    private var enteredAt: Date?, leftAt: Date?
    private var dragCount = NSPasteboard(name: .drag).changeCount
    private var pinned = false, bag = Set<AnyCancellable>()

    func start(pin: Tab?) {
        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        let host = NotchHostingView(rootView: NotchView(model: model))
        host.acceptDrops(model)
        panel.contentView = host
        catcher = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        catcher.level = panel.level
        catcher.collectionBehavior = panel.collectionBehavior
        catcher.backgroundColor = NSColor(white: 0, alpha: 0.01)   // fully clear windows never receive drags
        catcher.isOpaque = false
        catcher.hasShadow = false
        catcher.hidesOnDeactivate = false
        let strip = DropCatcher()
        strip.onHover = { [weak self] in self?.startPolling() }
        strip.onDrag = { [weak self] in self?.openForDrag() }
        strip.onDrop = { [weak self] pb in withAnimation(NotchModel.spring) { self?.model.shelf.take(pb) ?? false } }
        catcher.contentView = strip
        place()
        catcher.orderFrontRegardless()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }

        model.startServices()
        model.onPresent = { [weak self] in self?.panel.ignoresMouseEvents = false; self?.awaitPointer() }
        model.$wantsKeyboard.removeDuplicates().dropFirst().sink { [weak self] on in
            guard let panel = self?.panel else { return }
            panel.allowsKey = on
            if on { panel.makeKey() } else { panel.orderOut(nil); panel.orderFrontRegardless() }   // hands focus back
        }.store(in: &bag)

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.mouse(e) }
        }) { monitors.append(m) }

        if let pin { pinned = true; panel.ignoresMouseEvents = false; model.open(pin) }
    }

    private func place() {
        guard let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        top = CGPoint(x: s.frame.midX, y: s.frame.maxY)
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            model.notch = CGSize(width: r.minX - l.maxX, height: s.safeAreaInsets.top)
            top.x = (l.maxX + r.minX) / 2
        }
        let w = NotchModel.openSize.width + 80, h = NotchModel.openSize.height + 60
        panel.setFrame(NSRect(x: top.x - w / 2, y: top.y - h, width: w, height: h), display: true)
        let n = model.notch
        catcher.setFrame(NSRect(x: top.x - n.width / 2, y: top.y - n.height, width: n.width, height: n.height), display: true)
    }

    /// Outline in screen coordinates; reaches past the top edge so the very top row of pixels counts.
    private func outline(padX: CGFloat = 0, padBottom: CGFloat = 0) -> NSRect {
        let s = model.size
        return NSRect(x: top.x - s.width / 2 - padX, y: top.y - s.height - padBottom,
                      width: s.width + padX * 2, height: s.height + padBottom + 4)
    }

    private func mouse(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown:
            dragCount = NSPasteboard(name: .drag).changeCount
        case .leftMouseDragged:
            let pb = NSPasteboard(name: .drag)
            guard !model.isOpen, !model.isDictating, outline(padX: 90, padBottom: 60).contains(NSEvent.mouseLocation),
                  pb.changeCount != dragCount, pb.availableType(from: Shelf.types) != nil else { return }
            openForDrag()
        case .mouseMoved:
            if poll == nil, outline().contains(NSEvent.mouseLocation) { startPolling() }
        default: break
        }
    }

    private func openForDrag() {
        panel.ignoresMouseEvents = false
        model.open(.shelf)
        startPolling()
    }

    /// Runs only while the pointer is at the notch, so an idle notch costs nothing.
    private func startPolling() {
        guard poll == nil, !pinned else { return }
        enteredAt = Date(); leftAt = nil
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    /// For a panel that opened by itself: closing starts to apply once the pointer has been over it.
    private func awaitPointer() {
        poll?.invalidate(); poll = nil
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.model.isOpen { self.stopPolling() }
                else if self.outline().contains(NSEvent.mouseLocation) { self.poll?.invalidate(); self.poll = nil; self.startPolling() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    private func track() {
        let p = NSEvent.mouseLocation
        if !model.isOpen {
            guard outline().contains(p) else { return stopPolling() }
            if model.isDictating { panel.ignoresMouseEvents = false; return }   // its stop button must be clickable
            if let e = enteredAt, Date().timeIntervalSince(e) > 0.12 {
                panel.ignoresMouseEvents = false
                model.open()
            }
            return
        }
        // Never close mid-click or mid-drag.
        if outline(padX: 12, padBottom: 12).contains(p) || NSEvent.pressedMouseButtons != 0 { leftAt = nil; return }
        if leftAt == nil { leftAt = Date() }
        if Date().timeIntervalSince(leftAt!) > 0.3 { model.close(); stopPolling() }
    }

    private func stopPolling() {
        poll?.invalidate(); poll = nil
        panel.ignoresMouseEvents = true
    }
}
