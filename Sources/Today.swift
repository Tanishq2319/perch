import SwiftUI
import EventKit
import AVFoundation

@MainActor
final class Agenda: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id: String, title: String, start: Date, end: Date, color: Color, link: URL?
    }
    @Published private(set) var items: [Item] = []
    @Published private(set) var status = EKEventStore.authorizationStatus(for: .event)
    var onSoon: (Toast) -> Void = { _ in }
    private var store = EKEventStore()
    private var announced = Set<String>()

    func start() {
        refresh()
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
    }

    func requestAccess() {
        Task {
            _ = try? await store.requestFullAccessToEvents()
            store = EKEventStore()
            status = EKEventStore.authorizationStatus(for: .event)
            refresh()
        }
    }

    func refresh() {
        guard status == .fullAccess else { return }
        let now = Date(), cal = Calendar.current
        let end = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now))!
        let new = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
            .filter { e in !e.isAllDay && e.endDate > now && e.status != .canceled
                && e.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined }
            .sorted { $0.startDate < $1.startDate }.prefix(8)
            .map { Item(id: "\($0.calendarItemIdentifier)\($0.startDate.timeIntervalSince1970)", title: $0.title ?? "Busy", start: $0.startDate,
                        end: $0.endDate, color: Color(cgColor: $0.calendar.cgColor), link: Self.meetingLink($0)) }
        if new != items { items = new }
        for i in new where i.start > now && i.start.timeIntervalSince(now) < 330 && announced.insert(i.id).inserted {
            onSoon(.message("calendar", i.title, "in \(max(1, Int((i.start.timeIntervalSince(now) / 60).rounded()))) min"))
        }
    }

    private static func meetingLink(_ e: EKEvent) -> URL? {
        let text = [e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: " ")
        let pattern = #"https://([\w-]+\.)?(zoom\.us/j|meet\.google\.com|teams\.microsoft\.com/l|teams\.live\.com/meet|[\w-]*\.?webex\.com)/[^\s<>"]+"#
        return text.range(of: pattern, options: .regularExpression).flatMap { URL(string: String(text[$0])) }
    }
}

struct TodayTab: View {
    @ObservedObject var agenda: Agenda
    @ObservedObject var meeting: Meeting
    let toggleMeeting: () -> Void
    var body: some View {
        TimelineView(.everyMinute) { c in
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.date, format: .dateTime.weekday(.wide)).font(.system(size: 13, weight: .semibold)).foregroundStyle(.red)
                    Text(c.date, format: .dateTime.day()).font(.system(size: 52, weight: .semibold, design: .rounded))
                    Text(c.date, format: .dateTime.month(.wide).year()).font(.system(size: 12)).foregroundStyle(.secondary)
                }.frame(width: 120, alignment: .leading)
                events(now: max(c.date, Date())).frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 6) {
                    Button(action: toggleMeeting) {
                        Label(meeting.finishing ? "Writing…" : meeting.startedAt == nil ? "Take notes" : "Finish", systemImage: meeting.startedAt == nil ? "waveform" : "stop.fill")
                            .font(.system(size: 12.5, weight: .semibold)).frame(width: 128, height: 40)
                            .background(.red.opacity(meeting.startedAt == nil ? 0.35 : 0.7), in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(Press()).disabled(meeting.finishing)
                    Text(meeting.startedAt == nil ? "Writes down both sides of a call. Tell the others first." : meeting.lastLine.isEmpty ? "Listening…" : meeting.lastLine)
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3).frame(width: 128)
                }
            }
        }
    }

    @ViewBuilder private func events(now: Date) -> some View {
        if agenda.status == .notDetermined {
            Button(action: agenda.requestAccess) {
                Label("Show my calendar", systemImage: "calendar").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 18).frame(height: 38).background(.white.opacity(0.14), in: Capsule())
            }.buttonStyle(Press())
        } else if agenda.status != .fullAccess {
            Text("Calendar access is off. Turn it on for Perch in System Settings › Privacy & Security › Calendars.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        } else if agenda.items.isEmpty {
            Text("Nothing else today or tomorrow").font(.system(size: 13)).foregroundStyle(.secondary)
        } else {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(agenda.items) { i in
                        HStack(spacing: 10) {
                            Capsule().fill(i.color).frame(width: 4, height: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.title).font(.system(size: 13, weight: .semibold))
                                Text(when(i, now)).font(.system(size: 11)).foregroundStyle(.secondary)
                            }.lineLimit(1)
                            Spacer(minLength: 6)
                            if let l = i.link {
                                Button("Join") { NSWorkspace.shared.open(l) }.buttonStyle(Press())
                                    .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 13).frame(height: 25)
                                    .background(.green.opacity(0.75), in: Capsule())
                            }
                        }
                    }
                }
            }
        }
    }
    private func when(_ i: Agenda.Item, _ now: Date) -> String {
        let t = i.start.formatted(date: .omitted, time: .shortened)
        if i.start <= now { return "Now, until \(i.end.formatted(date: .omitted, time: .shortened))" }
        if !Calendar.current.isDate(i.start, inSameDayAs: now) { return "Tomorrow, \(t)" }
        let m = Int((i.start.timeIntervalSince(now) / 60).rounded(.up))
        return m < 60 ? "\(t), in \(m) min" : t
    }
}

// MARK: - Mirror

/// The camera is on only while this view is on screen. Nothing is recorded.
struct MirrorTab: View {
    @State private var allowed: Bool?
    var body: some View {
        Group {
            if allowed == true {
                CameraPreview().clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).aspectRatio(16 / 9, contentMode: .fit)
            } else if allowed == false {
                Text("Camera access is off. Turn it on for Perch in System Settings › Privacy & Security › Camera.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .task { allowed = await AVCaptureDevice.requestAccess(for: .video) }
    }
}

struct CameraPreview: NSViewRepresentable {
    func makeNSView(context _: Context) -> CameraView { CameraView() }
    func updateNSView(_: CameraView, context _: Context) {}
    static func dismantleNSView(_ v: CameraView, coordinator _: ()) { v.camera.stop() }
}
final class CameraView: NSView {
    let camera = Camera()
    override init(frame: NSRect) {
        super.init(frame: frame)
        let l = AVCaptureVideoPreviewLayer(session: camera.session)
        l.videoGravity = .resizeAspectFill
        l.backgroundColor = NSColor(white: 0.1, alpha: 1).cgColor
        layer = l
        wantsLayer = true
        camera.start()
    }
    required init?(coder _: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        if let c = (layer as? AVCaptureVideoPreviewLayer)?.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
    }
}
final class Camera: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "perch.camera")
    init() {
        if let d = AVCaptureDevice.default(for: .video), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) {
            session.addInput(i)
        }
    }
    func start() { queue.async { self.session.startRunning() } }
    func stop() { queue.async { self.session.stopRunning() } }
}
