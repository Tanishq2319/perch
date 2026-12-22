import AppKit
import SwiftUI
import Network
import Security

/// Websites that are down, failed Vercel deploys, and anything added through Local/.
@MainActor
final class Alerts: ObservableObject {
    struct Item: Identifiable, Equatable { let id: String, icon: String, color: Color, title: String, detail: String, date: Date, url: URL? }
    @Published private(set) var down: [URL: Date] = [:]
    @Published private(set) var deploys: [Item] = []
    @Published private(set) var checked: Date?
    #if LOCAL
    let sources: [AlertSource] = localAlertSources()
    #else
    let sources: [AlertSource] = []
    #endif
    var show: (Toast) -> Void = { _ in }
    private var misses: [URL: Int] = [:]
    private var seenDeploys: Set<String>?
    private let network = NWPathMonitor()
    private var online = true
    private let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    func start() {
        network.pathUpdateHandler = { [weak self] p in Task { @MainActor in self?.online = p.status == .satisfied } }
        network.start(queue: .main)
        for s in sources {
            s.show = { [weak self] in self?.show($0) }
            s.onChange = { [weak self] in self?.objectWillChange.send() }
            every(30) { _ in await s.refresh() }
        }
        every(120) { await $0.checkSites() }
        every(180) { await $0.checkDeploys() }
    }
    private func every(_ s: Double, _ work: @escaping @MainActor (Alerts) async -> Void) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            while let self { if online { await work(self) }; try? await Task.sleep(for: .seconds(s)) }
        }
    }

    private func checkSites() async {
        let sites = Prefs.shared.siteURLs
        let results = await withTaskGroup(of: (URL, Bool).self) { g in
            for u in sites { g.addTask { [web] in
                guard let (_, r) = try? await web.data(from: u) else { return (u, false) }
                return (u, ((r as? HTTPURLResponse)?.statusCode ?? 500) < 500)
            } }
            return await g.reduce(into: [URL: Bool]()) { $0[$1.0] = $1.1 }
        }
        guard online else { return }
        // If everything fails at once, it is this Mac's connection.
        if results.count > 1, !results.values.contains(true) { return }
        for (u, ok) in results {
            let name = u.host ?? u.absoluteString
            if ok {
                misses[u] = 0
                if down.removeValue(forKey: u) != nil { show(.message("checkmark.circle.fill", name, "Back up")) }
            } else {
                misses[u, default: 0] += 1
                if misses[u] == 2 { down[u] = Date(); show(.message("exclamationmark.triangle.fill", name, "Site is down")) }
            }
        }
        down = down.filter { results[$0.key] != nil }
        checked = Date()
    }

    private struct Deploys: Decodable { struct D: Decodable { let uid, name: String; let created: Double; let inspectorUrl: String? }; let deployments: [D] }

    private func checkDeploys() async {
        guard Prefs.shared.vercel else { deploys = []; return }
        let since = Int((Date().timeIntervalSince1970 - 86400) * 1000)
        guard let d = await Self.vercel("/v6/deployments?limit=10&state=ERROR&since=\(since)"), let r = try? JSONDecoder().decode(Deploys.self, from: d) else { return }
        deploys = r.deployments.map {
            Item(id: $0.uid, icon: "shippingbox.fill", color: .red, title: $0.name, detail: "Deploy failed", date: Date(timeIntervalSince1970: $0.created / 1000),
                 url: $0.inspectorUrl.flatMap(URL.init))
        }
        if let seen = seenDeploys, let n = deploys.first(where: { !seen.contains($0.id) }) { show(.message("shippingbox.fill", n.title, "Deploy failed")) }
        seenDeploys = Set(deploys.map(\.id))
    }
    /// Uses the Vercel CLI and its login, read-only.
    private nonisolated static func vercel(_ path: String) async -> Data? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let bin = ["\(home)/.local/bin/vercel", "/opt/homebrew/bin/vercel", "/usr/local/bin/vercel"].first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["api", path]
        p.environment = ["HOME": home, "PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
        p.currentDirectoryURL = Haiku.folder
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let limit = Task { try await Task.sleep(for: .seconds(40)); p.terminate() }
        defer { limit.cancel() }
        return out.fileHandleForReading.readDataToEndOfFile()
    }

    var items: [Item] {
        down.map { Item(id: $0.key.absoluteString, icon: "exclamationmark.triangle.fill", color: .red, title: $0.key.host ?? "", detail: "Site is down", date: $0.value, url: $0.key) }
            + (deploys + sources.flatMap(\.items)).sorted { $0.date > $1.date }
    }
}

/// Something else to watch. Put a Swift file in Local/ that defines `localAlertSources()`;
/// build.sh compiles it in, and git ignores it. See the README.
@MainActor
protocol AlertSource: AnyObject {
    var items: [Alerts.Item] { get }
    var setupTitle: String? { get }          // a button in the Alerts tab while something needs setting up
    var settings: AnyView { get }            // form rows for the Settings window
    var show: (Toast) -> Void { get set }
    var onChange: () -> Void { get set }
    func refresh() async                     // called every 30 seconds while online
}

struct AlertsTab: View {
    @ObservedObject var alerts: Alerts
    let settings: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(alerts.down.isEmpty ? .green : .red).frame(width: 7, height: 7)
                Text(Prefs.shared.siteURLs.isEmpty ? "No websites to watch yet" : alerts.checked == nil ? "Checking your sites…" : alerts.down.isEmpty ? "All \(Prefs.shared.siteURLs.count) sites are up" : "\(alerts.down.count) of \(Prefs.shared.siteURLs.count) sites down")
                Spacer()
                if Prefs.shared.siteURLs.isEmpty { Button("Add websites", action: settings).buttonStyle(Press()).foregroundStyle(.green) }
                ForEach(alerts.sources.compactMap(\.setupTitle), id: \.self) { Button($0, action: settings).buttonStyle(Press()).foregroundStyle(.green) }
            }.font(.system(size: 12, weight: .semibold))
            if alerts.items.isEmpty { Text("Nothing needs you").font(.system(size: 13)).foregroundStyle(.secondary).frame(maxHeight: .infinity) }
            else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(alerts.items) { i in
                            Button { if let u = i.url { NSWorkspace.shared.open(u) } } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: i.icon).foregroundStyle(i.color).frame(width: 18)
                                    Text(i.title).fontWeight(.semibold).layoutPriority(1)
                                    Text(i.detail).foregroundStyle(.secondary)
                                    Spacer(minLength: 6)
                                    Text(i.date, format: .relative(presentation: .named, unitsStyle: .abbreviated)).font(.system(size: 11)).foregroundStyle(.secondary).layoutPriority(1)
                                }.font(.system(size: 12.5)).lineLimit(1).padding(.horizontal, 11).frame(height: 30)
                                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}
