import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

struct NotchShape: Shape {
    var ear: CGFloat, corner: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(ear, corner) }
        set { ear = newValue.first; corner = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        let e = max(0, ear), c = max(0, min(corner, r.height / 2))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + e, y: r.minY + e), control: CGPoint(x: r.minX + e, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - c))
        p.addQuadCurve(to: CGPoint(x: r.minX + e + c, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e - c, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - c), control: CGPoint(x: r.maxX - e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - e, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    @ObservedObject var model: NotchModel
    @Namespace private var ns

    var body: some View {
        let shape = NotchShape(ear: model.ear, corner: model.corner)
        ZStack(alignment: .top) {
            shape.fill(.black)
            if model.isOpen {
                OpenView(model: model, media: model.media, ns: ns)
                    .frame(width: NotchModel.openSize.width, height: NotchModel.openSize.height)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.82, anchor: .top)).animation(NotchModel.spring.delay(0.05)),
                        removal: .opacity.animation(.easeOut(duration: 0.12))))
            } else if model.isDictating {
                DictationView(dictation: model.dictation, notch: model.notch).transition(.opacity)
            } else if let t = model.toast {
                ToastView(toast: t, model: model, battery: model.battery).transition(.opacity)
            } else if model.hasWings {
                Wings(model: model, media: model.media, timer: model.timer, claude: model.claude, shelf: model.shelf, ns: ns).transition(.opacity)
            }
        }
        .frame(width: model.size.width, height: model.size.height)
        .clipShape(shape)
        .shadow(color: .black.opacity(model.isOpen ? 0.45 : 0), radius: 14, y: 6)
        .animation(NotchModel.spring, value: model.hasWings)
        .animation(NotchModel.spring, value: model.timer.isActive)
        .animation(NotchModel.spring, value: model.isDictating)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Closed

struct Wings: View {
    let model: NotchModel
    @ObservedObject var media: Media
    @ObservedObject var timer: FocusTimer
    @ObservedObject var claude: ClaudeSessions
    @ObservedObject var shelf: Shelf
    let ns: Namespace.ID

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if model.meeting.startedAt != nil {
                    Image(systemName: "record.circle.fill").font(.system(size: 14)).foregroundStyle(.red).symbolEffect(.pulse)
                } else if !model.alerts.down.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(.red)
                } else if !claude.waiting.isEmpty {
                    StateIcon(state: .waiting).frame(width: 20, height: 20)
                } else if media.isPlaying {
                    Artwork(image: media.artwork, radius: 5).frame(width: 21, height: 21)
                        .matchedGeometryEffect(id: "art", in: ns)
                } else if timer.isActive {
                    Ring(value: timer.progress, color: .orange, width: 3).frame(width: 17, height: 17)
                } else if !shelf.files.isEmpty {
                    Image(systemName: "tray.full.fill").font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                } else if !claude.working.isEmpty {
                    Spark().frame(width: 18, height: 18)
                }
            }
            Spacer(minLength: model.notch.width)
            if Prefs.shared.pet { Pet(mood: model.mood).frame(width: 24, height: 22).padding(.trailing, 6) }
            if let t = model.meeting.startedAt {
                Text(t, style: .timer).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.red).frame(width: 40, alignment: .trailing)
            } else if timer.isActive {
                Text(timer.label).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(timer.isRunning ? .orange : .secondary)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy, value: timer.label)
            } else if !claude.waiting.isEmpty {
                Text("Claude").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.orange)
            } else if media.isPlaying {
                Bars(color: NSColor(media.tint)).frame(width: 20, height: 14)
            } else if !shelf.files.isEmpty || !claude.working.isEmpty {
                Text("\(shelf.files.isEmpty ? claude.working.count : shelf.files.count)").font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary).contentTransition(.numericText()).frame(width: 18)
            }
        }
        .padding(.horizontal, 15)
        .frame(height: model.notch.height)
    }
}

struct ToastView: View {
    let toast: Toast
    let model: NotchModel
    @ObservedObject var battery: Battery
    var body: some View {
        HStack(spacing: 0) {
            switch toast {
            case .power:
                Label(battery.isPlugged ? "Charging" : "Unplugged", systemImage: battery.isPlugged ? "bolt.fill" : "powerplug")
                    .symbolEffect(.bounce, value: battery.isPlugged)
                Spacer(minLength: model.notch.width)
                Text("\(battery.level)%").foregroundStyle(battery.color).monospacedDigit()
            case .timerDone:
                Label("Time’s up", systemImage: "bell.fill").foregroundStyle(.orange)
                Spacer(minLength: model.notch.width)
                Text("Take a break").foregroundStyle(.secondary)
            case .claudeDone(let p):
                Label(p, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Spacer(minLength: model.notch.width)
                Text("Claude is done").foregroundStyle(.secondary)
            case .claudeWaiting(let p):
                Label(p, systemImage: "exclamationmark.bubble.fill").foregroundStyle(.orange)
                Spacer(minLength: model.notch.width)
                Text("Needs you").foregroundStyle(.secondary)
            case .level(let icon, let v):
                Image(systemName: icon).font(.system(size: 14)).frame(width: 24, alignment: .leading)
                Spacer(minLength: model.notch.width)
                Capsule().fill(.white.opacity(0.22)).frame(width: 86, height: 6)
                    .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 86 * v) }
                    .animation(.snappy(duration: 0.15), value: v)
            case .message(let icon, let l, let r):
                Label(l, systemImage: icon)
                Spacer(minLength: model.notch.width)
                Text(r).foregroundStyle(.secondary)
            }
        }
        .labelStyle(TightLabel())
        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 15)
        .frame(height: model.notch.height)
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 4) { c.icon; c.title } }
}

// MARK: - Open

struct OpenView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var media: Media
    let ns: Namespace.ID
    @Namespace private var tabs
    @State private var named: Tab?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Tab.left, id: \.self, content: tabButton)
                Spacer()
                ForEach(Tab.right, id: \.self, content: tabButton)
                Button { model.close(); model.dictation.start() } label: {
                    Image(systemName: "mic.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
                        .frame(width: 28, height: 24).contentShape(Rectangle())
                }.help("Dictate (or hold fn)").accessibilityLabel("Dictate")
                SettingsMenu(model: model)
            }
            .buttonStyle(Press())
            .frame(height: model.notch.height)
            .padding(.horizontal, 26)
            .zIndex(1)

            Group {
                switch model.tab {
                case .home: HomeTab(media: media, ns: ns)
                case .claude:
                    if let r = model.approvals.pending.first {
                        ApprovalCard(request: r, more: model.approvals.pending.count - 1) { model.approvals.answer(r, allow: $0) }.id(r.id)
                    } else { ClaudeTab(claude: model.claude) }
                case .notes: NotesTab(model: model, notes: model.notes)
                case .clips: ClipsTab(history: model.clips) { c in model.close(); Task { await model.dictation.paste(c) } }
                case .alerts: AlertsTab(alerts: model.alerts) { model.close(); SettingsWindow.show(model) }
                case .answer: AnswerTab(answers: model.answers)
                case .today: TodayTab(agenda: model.agenda, meeting: model.meeting) { model.meeting.toggle(model.dictation) }
                case .mirror: MirrorTab()
                case .shelf: ShelfTab(shelf: model.shelf, targeted: model.isDropTarget)
                case .timer: TimerTab(timer: model.timer)
                case .stats: StatsTab(stats: model.stats, battery: model.battery)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32).padding(.top, 8).padding(.bottom, 20)
            .transition(.blurReplace)
        }
    }

    private func tabButton(_ t: Tab) -> some View {
        Button { withAnimation(.snappy(duration: 0.28)) { model.tab = t; model.wantsKeyboard = false } } label: {
            Image(systemName: t.icon).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.tab == t ? .white : .white.opacity(0.45))
                .frame(width: 33, height: 24)
                .background {
                    if model.tab == t {
                        Capsule().fill(.white.opacity(0.16)).matchedGeometryEffect(id: "tab", in: tabs)
                    }
                }
                .contentShape(Rectangle())
        }
        .onHover { named = $0 ? t : named == t ? nil : named }
        .overlay(alignment: .bottom) {
            if named == t {
                Text(t.name).font(.system(size: 10.5, weight: .semibold)).fixedSize().padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color(white: 0.2), in: Capsule()).offset(y: 18).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: named)
        .accessibilityLabel(t.name)
    }
}

struct SettingsMenu: View {
    let model: NotchModel
    var body: some View {
        Menu {
            Button("Settings…") { model.close(); SettingsWindow.show(model) }
            Button("Copy last dictation", action: model.dictation.copyLast).disabled(model.dictation.last.isEmpty)
            Button("Open meeting notes") { try? FileManager.default.createDirectory(at: Meeting.folder, withIntermediateDirectories: true); NSWorkspace.shared.open(Meeting.folder) }
            Divider()
            Button("Quit Perch") { NSApp.terminate(nil) }
        } label: { Image(systemName: "gearshape.fill").font(.system(size: 12)) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(.white.opacity(0.45))
        .frame(width: 28, height: 24)
        .accessibilityLabel("Settings")
    }
}

// MARK: Home

struct HomeTab: View {
    @ObservedObject var media: Media
    let ns: Namespace.ID

    var body: some View {
        if let t = media.track {
            HStack(spacing: 20) {
                Artwork(image: media.artwork, radius: 14)
                    .matchedGeometryEffect(id: "art", in: ns)
                    .frame(width: 112, height: 112)
                    .background {
                        Artwork(image: media.artwork, radius: 14).blur(radius: 26).opacity(media.isPlaying ? 0.6 : 0.15)
                    }
                    .scaleEffect(media.isPlaying ? 1 : 0.92)
                    .animation(.spring(response: 0.45, dampingFraction: 0.6), value: media.isPlaying)
                    .onTapGesture {
                        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.bundle) {
                            NSWorkspace.shared.openApplication(at: u, configuration: .init())
                        }
                    }
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.system(size: 15, weight: .semibold))
                            Text(t.artist).font(.system(size: 12.5)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).id(t.id).transition(.blurReplace)
                        Spacer(minLength: 12)
                        if media.isPlaying { Bars(color: NSColor(media.tint)).frame(width: 22, height: 16) }
                    }
                    .animation(.snappy, value: t.id)
                    Spacer(minLength: 4)
                    Scrubber(media: media)
                    Spacer(minLength: 2)
                    HStack(spacing: 22) {
                        control("backward.fill", "Previous", 15, media.previous)
                        control(media.isPlaying ? "pause.fill" : "play.fill", media.isPlaying ? "Pause" : "Play", 22, media.toggle)
                        control("forward.fill", "Next", 15, media.next)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(height: 118)
            }
        } else {
            TimelineView(.everyMinute) { c in
                VStack(spacing: 4) {
                    Text(c.date, format: .dateTime.hour().minute())
                        .font(.system(size: 46, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(c.date, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func control(_ icon: String, _ name: String, _ size: CGFloat, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.system(size: size)).contentTransition(.symbolEffect(.replace))
                .frame(width: 38, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(Press()).accessibilityLabel(name)
    }
}

struct Scrubber: View {
    @ObservedObject var media: Media
    @State private var drag: Double?
    @State private var hover = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: media.isPlaying ? 0.5 : 60)) { c in
            let d = media.track?.duration ?? 0
            let pos = drag.map { $0 * d } ?? media.position(at: max(c.date, Date()))
            HStack(spacing: 9) {
                Text(time(pos)).frame(width: 40, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(media.tint).frame(width: d > 0 ? g.size.width * pos / d : 0)
                    }
                    .frame(height: hover || drag != nil ? 7 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { hover = $0 }
                    .animation(.snappy(duration: 0.2), value: hover)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { drag = min(1, max(0, $0.location.x / g.size.width)) }
                        .onEnded { _ in if let v = drag, d > 0 { media.seek(to: v * d) }; drag = nil })
                }
                .frame(height: 16)
                Text(d > 0 ? time(d) : "Live").frame(width: 40, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
        }
    }
    private func time(_ s: Double) -> String {
        let s = Int(s)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: Timer

struct TimerTab: View {
    @ObservedObject var timer: FocusTimer
    var body: some View {
        if timer.isActive {
            HStack(spacing: 30) {
                ZStack {
                    Ring(value: timer.progress, color: .orange, width: 8)
                    Text(timer.label).font(.system(size: 25, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText(countsDown: true)).animation(.snappy, value: timer.label)
                }
                .frame(width: 112, height: 112)
                HStack(spacing: 10) {
                    round(timer.isRunning ? "pause.fill" : "play.fill", timer.isRunning ? "Pause" : "Resume") {
                        timer.isRunning ? timer.pause() : timer.resume()
                    }
                    round("plus", "Add a minute") { timer.addMinute() }
                    round("xmark", "Cancel") { withAnimation(NotchModel.spring) { timer.cancel() } }
                }
            }
        } else {
            VStack(spacing: 14) {
                Text("Start a focus timer").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach([5, 15, 25, 45], id: \.self) { m in
                        Button { withAnimation(NotchModel.spring) { timer.start(minutes: Double(m)) } } label: {
                            VStack(spacing: 0) {
                                Text("\(m)").font(.system(size: 25, weight: .semibold, design: .rounded))
                                Text("min").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            .frame(width: 88, height: 68)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(Press())
                    }
                }
            }
        }
    }
    private func round(_ icon: String, _ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48).background(.white.opacity(0.12), in: Circle())
        }.buttonStyle(Press()).help(name).accessibilityLabel(name)
    }
}

// MARK: Stats

struct StatsTab: View {
    @ObservedObject var stats: Stats
    @ObservedObject var battery: Battery
    var body: some View {
        HStack(spacing: 0) {
            gauge("CPU", stats.cpu, "in use", .cyan)
            gauge("Memory", stats.memory, stats.memoryText, .purple)
            gauge("Disk", stats.disk, stats.diskText, .orange)
            if battery.isPresent {
                gauge("Battery", Double(battery.level) / 100, battery.isPlugged ? "plugged in" : "on battery", .green)
            }
        }
        .task {   // refreshes only while this tab is on screen
            stats.refresh()
            try? await Task.sleep(for: .milliseconds(300))
            while !Task.isCancelled {
                withAnimation(.smooth(duration: 0.7)) { stats.refresh() }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }
    private func gauge(_ name: String, _ v: Double, _ detail: String, _ c: Color) -> some View {
        VStack(spacing: 7) {
            ZStack {
                Ring(value: v, color: c, width: 6)
                Text("\(Int((v * 100).rounded()))%").font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit().contentTransition(.numericText())
            }.frame(width: 72, height: 72)
            VStack(spacing: 1) {
                Text(name).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity)
    }
}

// MARK: - Pieces

struct Press: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed ? 0.86 : hover ? 1.07 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.55), value: c.isPressed)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hover)
            .onHover { hover = $0 }
    }
}

struct Artwork: View {
    let image: NSImage?, radius: CGFloat
    var body: some View {
        Color.white.opacity(0.1)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFill() }
                else { Image(systemName: "music.note").foregroundStyle(.secondary) }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct Ring: View {
    let value: Double, color: Color, width: CGFloat
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.22), lineWidth: width)
            Circle().trim(from: 0, to: min(1, max(0, value)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round)).rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.5), value: value)
        }.padding(width / 2)
    }
}

/// Decorative equaliser. Core Animation runs it off-process, so it uses almost no CPU here.
struct Bars: NSViewRepresentable {
    let color: NSColor
    func makeNSView(context _: Context) -> BarsView { BarsView() }
    func updateNSView(_ v: BarsView, context _: Context) { v.bars.forEach { $0.backgroundColor = color.cgColor } }
}

final class BarsView: NSView {
    let bars = (0..<4).map { _ in CALayer() }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        bars.forEach { layer?.addSublayer($0) }
    }
    required init?(coder _: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width / 7
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, b) in bars.enumerated() {
            b.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            b.position = CGPoint(x: w / 2 + CGFloat(i) * w * 2, y: bounds.midY)
            b.cornerRadius = w / 2
        }
        CATransaction.commit()
        animate()
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); RealBars.shared.views.add(self); animate() }

    func set(_ levels: [CGFloat]) {
        CATransaction.begin(); CATransaction.setAnimationDuration(0.07)
        for (b, l) in zip(bars, levels) { b.transform = CATransform3DMakeScale(1, l, 1) }
        CATransaction.commit()
    }
    func restart() { bars.forEach { $0.removeAllAnimations(); $0.transform = CATransform3DIdentity }; animate() }

    private func animate() {
        guard window != nil, !RealBars.shared.isOn else { return }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (i, b) in bars.enumerated() where b.animation(forKey: "bounce") == nil {
            if still { b.transform = CATransform3DMakeScale(1, [0.5, 0.9, 0.65, 0.4][i], 1); continue }
            let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
            a.values = [[0.3, 0.9, 0.45, 1, 0.3], [0.8, 0.35, 1, 0.5, 0.8], [0.5, 1, 0.3, 0.75, 0.5], [0.9, 0.4, 0.7, 0.25, 0.9]][i]
            a.duration = [1.1, 0.95, 1.25, 1.05][i]
            a.repeatCount = .infinity
            a.calculationMode = .cubic
            a.isRemovedOnCompletion = false
            b.add(a, forKey: "bounce")
        }
    }
}
