import AppKit
import SwiftUI

/// Permission requests from Claude Code, passed along by claude-hook.sh as files in a private folder.
@MainActor
final class Approvals: ObservableObject {
    struct Request: Identifiable, Equatable {
        let id: String, pid: Int32, session: String, project: String, tool: String, note: String, detail: String, seen: Date
    }
    @Published private(set) var pending: [Request] = []
    @Published private(set) var isInstalled = false
    @Published private(set) var problem: String?
    var isWaiting: (String) -> Bool = { _ in true }

    private let dir = Haiku.folder.appendingPathComponent("approvals", isDirectory: true)
    private let hook = Haiku.folder.appendingPathComponent("claude-hook.sh")
    private let settings = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    private var watcher: DispatchSourceFileSystemObject?
    private let command = #"P="$HOME/Library/Application Support/Perch/claude-hook.sh"; if [ -x "$P" ]; then exec "$P"; fi"#

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? "\(getpid())".write(to: dir.appendingPathComponent("app.pid"), atomically: true, encoding: .utf8)
        isInstalled = ((try? String(contentsOf: settings, encoding: .utf8)) ?? "").contains("Perch/claude-hook.sh")
        if isInstalled { copyHook() }
        let fd = open(dir.path, O_EVTONLY)
        if fd >= 0 {
            let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            w.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
            w.resume(); watcher = w
        }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
    }

    private func refresh() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        if names.isEmpty && pending.isEmpty { return }
        var next: [Request] = []
        for n in names {
            let id = String(n.dropLast(5)), url = dir.appendingPathComponent(n)
            let r = pending.first { $0.id == id } ?? load(id, url)
            // Gone when the hook has ended, or when the question was answered in the terminal.
            guard let r, kill(r.pid, 0) == 0, Date().timeIntervalSince(r.seen) < 4 || isWaiting(r.session) else {
                try? FileManager.default.removeItem(at: url); continue
            }
            next.append(r)
        }
        if next != pending { withAnimation(NotchModel.spring) { pending = next } }
    }

    private func load(_ id: String, _ url: URL) -> Request? {
        guard let d = try? Data(contentsOf: url), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let pid = Int32(id.prefix { $0 != "-" }) else { return nil }
        let input = j["tool_input"] as? [String: Any] ?? [:]
        let detail: String
        if let c = input["command"] as? String { detail = c }
        else {
            detail = input.sorted { ($0.key == "file_path" ? "" : $0.key) < ($1.key == "file_path" ? "" : $1.key) }.map { k, v in
                let s = v as? String ?? (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .prettyPrinted])).map { String(decoding: $0, as: UTF8.self) } ?? "\(v)"
                return "\(k): \(s)"
            }.joined(separator: "\n")
        }
        return Request(id: id, pid: pid, session: j["session_id"] as? String ?? "", project: ((j["cwd"] as? String ?? "") as NSString).lastPathComponent,
                       tool: j["tool_name"] as? String ?? "?", note: input["description"] as? String ?? "", detail: detail, seen: Date())
    }

    func answer(_ r: Request, allow: Bool) {
        var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if !allow { decision["message"] = "The user denied this from the notch." }
        let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        if let d = try? JSONSerialization.data(withJSONObject: out) { try? d.write(to: dir.appendingPathComponent(r.id + ".answer"), options: .atomic) }
        withAnimation(NotchModel.spring) { pending.removeAll { $0.id == r.id } }
    }

    // MARK: Adding and removing the hook

    private func copyHook() {
        guard let src = Bundle.main.url(forResource: "claude-hook", withExtension: "sh"), let d = try? Data(contentsOf: src) else { return }
        try? d.write(to: hook, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
    }

    func setInstalled(_ on: Bool) {
        problem = nil
        copyHook()
        // jq keeps the rest of the file, and its order, as it is.
        let filter = on
            ? #".hooks.PermissionRequest = ((.hooks.PermissionRequest // []) + [{"matcher":"*","hooks":[{"type":"command","command":$c,"timeout":600}]}])"#
            : #".hooks.PermissionRequest |= map(select(any(.hooks[]?; .command == $c) | not)) | if .hooks.PermissionRequest == [] then del(.hooks.PermissionRequest) else . end | if .hooks == {} then del(.hooks) else . end"#
        do {
            let before = try Data(contentsOf: settings)
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/jq")
            p.arguments = ["--arg", "c", command, filter, settings.path]
            p.standardOutput = out
            try p.run()
            let after = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0, (try? JSONSerialization.jsonObject(with: after)) is [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            try before.write(to: Haiku.folder.appendingPathComponent("claude-settings-backup.json"), options: .atomic)
            try after.write(to: settings, options: .atomic)
            isInstalled = on
        } catch { problem = "Couldn’t update Claude’s settings. Nothing was changed." }
    }
}

struct ApprovalCard: View {
    let request: Approvals.Request, more: Int, answer: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(.orange)
                Text(request.project).fontWeight(.semibold)
                Text("wants to use \(request.tool)").foregroundStyle(.secondary)
                Spacer()
                if more > 0 { Text("+\(more) more").foregroundStyle(.secondary) }
            }.font(.system(size: 12.5)).lineLimit(1)
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if !request.note.isEmpty { Text(request.note).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                        Text(request.detail).font(.system(size: 11.5, design: .monospaced))
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
                }
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                VStack(spacing: 8) {
                    button("Allow", .green) { answer(true) }
                    button("Deny", .red) { answer(false) }
                }
            }
        }
    }
    private func button(_ t: String, _ c: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 13, weight: .semibold)).frame(width: 92, height: 40).background(c.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(Press())
    }
}
