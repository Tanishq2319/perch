import Foundation

/// One question to Claude Haiku: with the user's API key if they saved one, otherwise through the
/// Claude Code login already on this Mac. Claude Code boots while the user is still talking, then
/// answers in about a second.
final class Haiku: @unchecked Sendable {
    /// Perch's own folder; also an empty-of-projects working directory, so no CLAUDE.md is picked up.
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Perch")

    static let model = "claude-haiku-5-5"
    /// Why the last question failed, when there is something the user can do about it.
    static var problem: String?

    private let process = Process(), input = Pipe(), output = Pipe()
    private var api: (key: String, system: String, search: Bool)?
    var apiBase = APIKey.base   // tests point this at a local server

    static var claudeCode: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    static func prompt(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    init?(_ promptName: String, webSearch: Bool = false) {
        let region = Locale.current.region.flatMap { Locale(identifier: "en").localizedString(forRegionCode: $0.identifier) } ?? "an unknown country"
        let prompt = Self.prompt(promptName).replacingOccurrences(of: "{region}", with: region)
        guard !prompt.isEmpty else { return nil }
        if let key = APIKey.value { api = (key, prompt, webSearch); return }
        guard let bin = Self.claudeCode else {
            Self.problem = "Claude isn’t set up. Install Claude Code, or add an API key in Settings."
            return nil
        }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = ["-p", "--model", Self.model, "--effort", "low", "--input-format", "stream-json",
                             "--output-format", "stream-json", "--verbose", "--strict-mcp-config", "--setting-sources", "",
                             "--disable-slash-commands", "--no-session-persistence", "--system-prompt", prompt,
                             "--tools", webSearch ? "WebSearch" : ""] + (webSearch ? ["--allowedTools", "WebSearch"] : [])
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC") }
        env["MAX_THINKING_TOKENS"] = "0"
        process.environment = env
        process.currentDirectoryURL = Self.folder
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
    }

    func quit() { if api == nil, process.isRunning { process.terminate() } }

    private struct Reply: Decodable { let type: String, is_error: Bool?, result: String? }

    /// nil when Haiku is offline, too slow or returns an error.
    func send(_ text: String, timeout: Double) async -> String? {
        Self.problem = nil
        if let api { return await ask(api, text, timeout) }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        guard var line = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        line.append(0x0A)
        do { try input.fileHandleForWriting.write(contentsOf: line) } catch { return nil }
        // Quitting the process ends the read below, which makes this the timeout.
        let limit = Task { try await Task.sleep(for: .seconds(timeout)); quit() }
        defer { limit.cancel(); quit() }
        for await l in output.fileHandleForReading.lineStream() {
            guard let r = try? JSONDecoder().decode(Reply.self, from: Data(l.utf8)), r.type == "result" else { continue }
            let s = (r.result ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return r.is_error == true || s.isEmpty ? nil : s
        }
        return nil
    }

    private func ask(_ api: (key: String, system: String, search: Bool), _ text: String, _ timeout: Double) async -> String? {
        var messages: [[String: Any]] = [["role": "user", "content": text]], sources: [String] = []
        let end = Date().addingTimeInterval(timeout)
        // A long web search can pause; sending its content back lets it carry on.
        for _ in 0..<4 {
            var body: [String: Any] = ["model": Self.model, "max_tokens": 8000, "system": api.system, "messages": messages,
                                       "thinking": ["type": "disabled"], "output_config": ["effort": "low"]]
            if api.search { body["tools"] = [["type": "web_search_20260318", "name": "web_search", "max_uses": 3, "allowed_callers": ["direct"]] as [String: Any]] }
            var q = APIKey.request("/v1/messages", key: api.key, base: apiBase)
            q.httpMethod = "POST"
            q.timeoutInterval = max(1, end.timeIntervalSinceNow)
            q.httpBody = try? JSONSerialization.data(withJSONObject: body)
            guard let (d, r) = try? await URLSession.shared.data(for: q) else { return nil }
            let code = (r as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let content = j["content"] as? [[String: Any]] else {
                Self.problem = APIKey.problem(code); return nil
            }
            for c in content.flatMap({ $0["citations"] as? [[String: Any]] ?? [] }) {
                guard let u = c["url"] as? String, let host = URL(string: u)?.host, !sources.contains(where: { $0.contains("](\(u))") }) else { continue }
                sources.append("[\(host)](\(u))")
            }
            switch j["stop_reason"] as? String {
            case "pause_turn": messages.append(["role": "assistant", "content": content])
            case "end_turn":
                // Only the answer itself, not remarks made before a search.
                let last = content.lastIndex { $0["type"] as? String != "text" }.map { $0 + 1 } ?? 0
                let s = content[last...].compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s + (sources.isEmpty ? "" : "\n\nSources: " + sources.prefix(4).joined(separator: ", "))
            default: return nil   // cut off or declined: better nothing than half a text
            }
        }
        return nil
    }

    /// Cleans up dictated text. nil means: keep the raw words.
    func polish(_ text: String, place: String = "", names: [String] = []) async -> String? {
        var m = ""
        if !place.isEmpty { m += "<place>\(place)</place>\n" }
        if !names.isEmpty { m += "<names>\(names.joined(separator: ", "))</names>\n" }
        let s = await send(m + "<transcript>\n\(text)\n</transcript>", timeout: 6 + Double(text.count) / 300)
        return s.flatMap { $0.count < text.count * 2 + 80 ? $0 : nil }
    }
}
