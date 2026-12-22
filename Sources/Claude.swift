import AppKit
import SwiftUI

/// Live state of every Claude Code session on this Mac, read from the status files that Claude Code
/// itself keeps in ~/.claude/sessions. Read-only: no hooks and no changes to Claude's settings.
@MainActor
final class ClaudeSessions: ObservableObject {
    enum State: Int { case waiting, working, idle }
    struct Session: Identifiable, Equatable {
        let id: String, pid: Int32, project: String, name: String
        let state: State, since: Date
    }
    private struct File: Decodable {
        let pid: Int32, sessionId: String, cwd: String
        let status: String?, kind: String?, name: String?
        let statusUpdatedAt: Double?
    }

    @Published private(set) var sessions: [Session] = []
    var onChange: (Toast) -> Void = { _ in }
    private var cache: [String: (Date, File)] = [:]
    private var loaded = false
    private let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")

    var waiting: [Session] { sessions.filter { $0.state == .waiting } }
    var working: [Session] { sessions.filter { $0.state == .working } }

    func start() {
        refresh()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
    }

    private func refresh() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var fresh: [String: (Date, File)] = [:]
        for u in urls where u.pathExtension == "json" {
            var st = stat()
            guard stat(u.path, &st) == 0 else { continue }
            let m = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
            if let c = cache[u.path], c.0 == m { fresh[u.path] = c }
            else if let d = try? Data(contentsOf: u), let f = try? JSONDecoder().decode(File.self, from: d) { fresh[u.path] = (m, f) }
            else if let c = cache[u.path] { fresh[u.path] = c }   // caught mid-write
        }
        cache = fresh

        let live = fresh.values.map(\.1).filter {
            ($0.kind ?? "interactive") == "interactive" && $0.cwd != Haiku.folder.path && kill($0.pid, 0) == 0
        }
        let new: [Session] = live.map { (f: File) -> Session in
            Session(id: f.sessionId, pid: f.pid, project: (f.cwd as NSString).lastPathComponent, name: f.name ?? "",
                    state: f.status == "waiting" ? .waiting : f.status == "busy" ? .working : .idle,
                    since: Date(timeIntervalSince1970: (f.statusUpdatedAt ?? 0) / 1000))
        }.sorted { (a: Session, b: Session) -> Bool in
            a.state == b.state ? a.since > b.since : a.state.rawValue < b.state.rawValue
        }
        guard new != sessions else { return }

        let old = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        withAnimation(NotchModel.spring) { sessions = new }
        if loaded {
            for s in new {
                guard let o = old[s.id], o.state != s.state else { continue }
                if s.state == .waiting { onChange(.claudeWaiting(s.project)) }
                else if s.state == .idle, o.state == .working, s.since.timeIntervalSince(o.since) > 8 { onChange(.claudeDone(s.project)) }
            }
        }
        loaded = true
    }

    /// Brings the session's terminal forward; in Terminal.app, the exact tab.
    func focus(_ s: Session) {
        func info(_ pid: Int32) -> proc_bsdinfo? {
            var i = proc_bsdinfo()
            let n = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, n) == n ? i : nil
        }
        var pid = s.pid, app: NSRunningApplication?
        while pid > 1 {
            if let a = NSRunningApplication(processIdentifier: pid), a.activationPolicy == .regular { app = a; break }
            // `login` is owned by root, so proc_pidinfo is refused there; sysctl is not.
            var k = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
            var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &k, &size, nil, 0) == 0, size > 0 else { break }
            pid = k.kp_eproc.e_ppid
        }
        guard let app else { return }
        if app.bundleIdentifier == "com.apple.Terminal", let i = info(s.pid), let n = devname(dev_t(bitPattern: i.e_tdev), S_IFCHR) {
            let script = """
            tell application "Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "/dev/\(String(cString: n))" then
                    set selected of t to true
                    set index of w to 1
                  end if
                end repeat
              end repeat
              activate
            end tell
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            try? p.run()
        } else { app.activate() }
    }
}

struct ClaudeTab: View {
    @ObservedObject var claude: ClaudeSessions
    var body: some View {
        if claude.sessions.isEmpty {
            VStack(spacing: 7) {
                Image(systemName: "sparkle").font(.system(size: 26))
                Text("No Claude Code sessions running").font(.system(size: 13, weight: .medium))
            }.foregroundStyle(.white.opacity(0.5))
        } else {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(claude.sessions) { s in Row(session: s) { claude.focus(s) } }
                }
            }
        }
    }

    struct Row: View {
        let session: ClaudeSessions.Session, act: () -> Void
        @State private var hover = false
        var body: some View {
            Button(action: act) {
                HStack(spacing: 10) {
                    StateIcon(state: session.state).frame(width: 16, height: 16)
                    Text(session.project).font(.system(size: 13, weight: .semibold)).layoutPriority(1)
                    Text(session.name).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    TimelineView(.periodic(from: .now, by: 1)) { c in
                        Text(status(c.date)).font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(session.state == .waiting ? .orange : .secondary)
                    }.layoutPriority(1)
                }
                .lineLimit(1).padding(.horizontal, 11).frame(height: 31)
                .background(.white.opacity(hover ? 0.15 : 0.06), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hover = $0 }
        }
        private func status(_ now: Date) -> String {
            let s = max(0, Int(now.timeIntervalSince(session.since)))
            let t = s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : s < 86400 ? "\(s / 3600)h" : "\(s / 86400)d"
            switch session.state {
            case .waiting: return "Needs you · \(t)"
            case .working: return "Working · \(t)"
            case .idle: return "Idle · \(t)"
            }
        }
    }
}

struct StateIcon: View {
    let state: ClaudeSessions.State
    var body: some View {
        switch state {
        case .waiting: Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 13)).foregroundStyle(.orange)
        case .working: Spark()
        case .idle: Circle().fill(.white.opacity(0.3)).frame(width: 7, height: 7)
        }
    }
}

/// Slowly turning spark, animated by Core Animation.
struct Spark: NSViewRepresentable {
    func makeNSView(context _: Context) -> SparkView { SparkView() }
    func updateNSView(_: SparkView, context _: Context) {}
}
final class SparkView: NSView {
    private let shape = CAShapeLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.strokeColor = NSColor(red: 0.91, green: 0.52, blue: 0.38, alpha: 1).cgColor
        shape.lineCap = .round
        layer?.addSublayer(shape)
    }
    required init?(coder _: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let r = min(bounds.width, bounds.height) / 2, p = CGMutablePath()
        for i in 0..<8 {
            let a = CGFloat(i) * .pi / 4
            p.move(to: CGPoint(x: cos(a) * r * 0.3, y: sin(a) * r * 0.3))
            p.addLine(to: CGPoint(x: cos(a) * r * 0.88, y: sin(a) * r * 0.88))
        }
        shape.path = p
        shape.lineWidth = r * 0.24
        shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
        animate()
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); animate() }
    private func animate() {
        guard window != nil, shape.animation(forKey: "spin") == nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation")
        spin.byValue = -CGFloat.pi * 2; spin.duration = 5; spin.repeatCount = .infinity
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 0.75; pulse.toValue = 1.05; pulse.duration = 0.7
        pulse.autoreverses = true; pulse.repeatCount = .infinity
        for a in [spin, pulse] { a.isRemovedOnCompletion = false }
        shape.add(spin, forKey: "spin"); shape.add(pulse, forKey: "pulse")
    }
}
