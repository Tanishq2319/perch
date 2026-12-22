import Foundation

/// One question to Claude Haiku, through the Claude Code login already on this Mac.
/// The process boots while the user is still talking, then answers in about a second.
final class Haiku: @unchecked Sendable {
    /// Perch's own folder; also an empty-of-projects working directory, so no CLAUDE.md is picked up.
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Perch")

    private let process = Process(), input = Pipe(), output = Pipe()

    static func prompt(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    init?(_ promptName: String, webSearch: Bool = false) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let bin = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let region = Locale.current.region.flatMap { Locale(identifier: "en").localizedString(forRegionCode: $0.identifier) } ?? "an unknown country"
        let prompt = Self.prompt(promptName).replacingOccurrences(of: "{region}", with: region)
        guard !prompt.isEmpty else { return nil }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = ["-p", "--model", "claude-haiku-5-5", "--effort", "low", "--input-format", "stream-json",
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

    func quit() { if process.isRunning { process.terminate() } }

    private struct Reply: Decodable { let type: String, is_error: Bool?, result: String? }

    /// nil when Haiku is offline, too slow or returns an error.
    func send(_ text: String, timeout: Double) async -> String? {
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

    /// Cleans up dictated text. nil means: keep the raw words.
    func polish(_ text: String, place: String = "", names: [String] = []) async -> String? {
        var m = ""
        if !place.isEmpty { m += "<place>\(place)</place>\n" }
        if !names.isEmpty { m += "<names>\(names.joined(separator: ", "))</names>\n" }
        let s = await send(m + "<transcript>\n\(text)\n</transcript>", timeout: 6 + Double(text.count) / 300)
        return s.flatMap { $0.count < text.count * 2 + 80 ? $0 : nil }
    }
}
