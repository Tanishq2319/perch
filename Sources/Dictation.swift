import AppKit
import SwiftUI
import Speech
import AVFoundation
import Carbon.HIToolbox
import os

/// Lengths and app names only, never what was said.
private let log = Logger(subsystem: "local.perch.notch", category: "dictation")

/// System-wide dictation. Apple's on-device model turns speech into text, so audio never leaves the Mac;
/// the text then goes to Claude Haiku to be cleaned up and formatted.
@MainActor
final class Dictation: ObservableObject {
    enum Phase { case idle, listening, finishing }
    /// What to do with the words: type them, ask Claude, change the selected text, or keep a note.
    enum Mode: String { case type, ask, edit, note }
    @Published private(set) var mode = Mode.type
    var onAsk: (String) -> Void = { _ in }
    var onNote: (String) -> Void = { _ in }
    var holdClipboard: (Bool) -> Void = { _ in }   // keeps our own clipboard use out of the history
    var whenTrusted: () -> Void = {}
    private var helper: Haiku?, place = ""
    @Published private(set) var phase = Phase.idle
    @Published private(set) var text = ""
    @Published private(set) var level: CGFloat = 0
    private(set) var last = ""
    var onToast: (Toast) -> Void = { _ in }
    var testFile: URL?   // spoken audio to use instead of the microphone

    private let locale = Locale.current.region == .india ? Locale(identifier: "en_IN") : Locale.current
    private var stopSignal: AsyncStream<Void>.Continuation?
    private var cancelled = false
    private var escape: HotKey?
    private var fnPress: Task<Void, Never>?, fnStarted = false, keyWatch: Any?

    /// Hold fn to talk, let go to finish. Watching fn needs the Accessibility permission, as does pasting.
    func install() {
        Task { await warmUp() }
        Task { [self] in
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                while !AXIsProcessTrusted() { try? await Task.sleep(for: .seconds(2)) }
            }
            whenTrusted()
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                let isFn = e.keyCode == kVK_Function, flags = e.modifierFlags
                MainActor.assumeIsolated {
                    if isFn { self?.fn(flags.contains(.function), flags) } else { self?.pick(flags) }
                }
            }
        }
    }

    /// A modifier pressed while fn is held picks the mode, and it sticks for that dictation.
    private func pick(_ f: NSEvent.ModifierFlags) {
        guard fnPress != nil, phase != .finishing else { return }
        let m: Mode? = f.contains(.control) ? .ask : f.contains(.shift) ? .edit : f.contains(.option) ? .note : nil
        guard let m, m != mode else { return }
        withAnimation(.snappy) { mode = m }
        if phase == .listening { prepareHelper() }
    }

    private func prepareHelper() {
        helper?.quit()
        switch mode {
        case .type, .note: helper = Haiku("polish-prompt")
        case .edit: helper = Haiku("edit-prompt")
        case .ask: helper = nil   // the answer panel starts its own
        }
    }

    private func fn(_ down: Bool, _ flags: NSEvent.ModifierFlags) {
        fnPress?.cancel(); fnPress = nil
        if let keyWatch { NSEvent.removeMonitor(keyWatch) }
        keyWatch = nil
        guard down else { if fnStarted { fnStarted = false; stop() }; return }
        guard phase == .idle else { return }
        // Any other key means fn is being used as a modifier (fn+arrow, fn+F5). Watched only while fn is held.
        keyWatch = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fnPress?.cancel()
                if self.fnStarted { self.fnStarted = false; self.cancel() }
            }
        }
        mode = .type
        fnPress = Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            fnStarted = true
            start(mode)
        }
        pick(flags)
    }

    func makeTranscriber(live: Bool = true) async -> SpeechTranscriber {
        let l = await SpeechTranscriber.supportedLocale(equivalentTo: locale) ?? Locale(identifier: "en_US")
        return SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: live ? [.volatileResults, .fastResults] : [], attributeOptions: [])
    }
    var context: AnalysisContext {
        let c = AnalysisContext()
        c.contextualStrings[.general] = Prefs.shared.names
        return c
    }
    func makeAnalyzer(_ t: SpeechTranscriber) -> SpeechAnalyzer {
        SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
    }

    /// Fetches the language model if it is missing and loads it, so the first use is as quick as the rest.
    private func warmUp() async {
        let t = await makeTranscriber()
        if let r = try? await AssetInventory.assetInstallationRequest(supporting: [t]) { try? await r.downloadAndInstall() }
        let a = makeAnalyzer(t)
        try? await a.prepareToAnalyze(in: await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]))
        await a.cancelAndFinishNow()
    }

    func stop() { stopSignal?.finish() }
    func cancel() { cancelled = true; stop() }

    func start(_ m: Mode = .type) {
        guard phase == .idle else { return }
        mode = m
        place = Self.currentPlace()
        prepareHelper()
        text = ""; level = 0; cancelled = false
        withAnimation(NotchModel.spring) { phase = .listening }
        escape = HotKey(key: kVK_Escape, modifiers: 0, down: { [weak self] in self?.cancel() }, up: {})
        let (stopped, signal) = AsyncStream<Void>.makeStream()
        stopSignal = signal
        Task {
            var result = ""
            do {
                result = try await session(until: stopped).trimmingCharacters(in: .whitespacesAndNewlines)
                let heard = result.count
                log.notice("transcribed")
                if !cancelled, !result.isEmpty {
                    if mode == .type || mode == .note {
                        result = await helper?.polish(result, place: mode == .type ? place : "", names: Prefs.shared.names) ?? result
                    } else if mode == .edit { result = await edit(result) ?? "" }
                }
                log.notice("heard \(heard, privacy: .public) characters, writing \(result.count, privacy: .public), cancelled \(self.cancelled, privacy: .public), \(self.mode.rawValue, privacy: .public)")
                if heard == 0, !cancelled { onToast(.message("mic.fill", "Heard nothing", "Try again")) }
            }
            catch is MicDenied { onToast(.message("mic.slash.fill", "Mic is off", "Check Settings")) }
            catch { log.notice("\(error, privacy: .public)"); onToast(.message("mic.slash.fill", "Dictation", "Didn’t work")) }
            helper?.quit(); helper = nil
            escape = nil
            withAnimation(NotchModel.spring) { phase = .idle }
            guard !cancelled, !result.isEmpty else { return }
            switch mode {
            case .type, .edit: last = result; await insert(result)
            case .ask: onAsk(result)
            case .note: onNote(result)
            }
        }
    }

    private struct MicDenied: Error {}

    private func session(until stopped: AsyncStream<Void>) async throws -> String {
        guard testFile != nil ? true : await AVCaptureDevice.requestAccess(for: .audio) else { throw MicDenied() }
        let t = await makeTranscriber()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw CocoaError(.featureUnsupported) }
        let setLevel: @Sendable (CGFloat) -> Void = { [weak self] l in Task { @MainActor in self?.level = l } }
        // Record first and set up the model second: speech queues in the stream, so no opening words are lost.
        let mic = try testFile.map { try Microphone(file: $0, format: format, level: setLevel) } ?? Microphone(format: format, level: setLevel)
        defer { mic.stop() }
        let analyzer = makeAnalyzer(t)
        let reader = Task { () throws -> String in
            var final = ""
            for try await r in t.results {
                let s = String(r.text.characters)
                if r.isFinal { final += s; text = final } else { text = final + s }
            }
            return final
        }
        do {
            try? await analyzer.setContext(context)
            try await analyzer.start(inputSequence: mic.input)
            for await _ in stopped {}
            if cancelled { reader.cancel(); await analyzer.cancelAndFinishNow(); return "" }
            withAnimation(.snappy) { phase = .finishing }
            try? await Task.sleep(for: .milliseconds(80))   // let the last syllable reach the buffer
            mic.stop()
            log.notice("recording stopped")
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await reader.value
        } catch { reader.cancel(); await analyzer.cancelAndFinishNow(); throw error }
    }

    // MARK: Typing the result

    private struct Saved { let items: [NSPasteboardItem] }
    private func saveClipboard() -> Saved {
        holdClipboard(true)
        return Saved(items: (NSPasteboard.general.pasteboardItems ?? []).map { item in
            let c = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { c.setData(d, forType: t) } }
            return c
        })
    }
    private func restore(_ s: Saved, ifStill count: Int) {
        let pb = NSPasteboard.general
        if pb.changeCount == count { pb.clearContents(); pb.writeObjects(s.items) }
        holdClipboard(false)
    }
    private func command(_ key: Int) async {
        // Held shortcut keys would turn ⌘V into something else.
        for _ in 0..<60 where !NSEvent.modifierFlags.isDisjoint(with: [.control, .option, .shift, .command]) {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(key), keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cgSessionEventTap)
        }
    }

    /// Reads the selected text, applies the spoken instruction, and returns what should replace it.
    private func edit(_ instruction: String) async -> String? {
        let pb = NSPasteboard.general, saved = saveClipboard(), before = pb.changeCount
        await command(kVK_ANSI_C)
        for _ in 0..<30 where pb.changeCount == before { try? await Task.sleep(for: .milliseconds(25)) }
        let selected = pb.changeCount == before ? nil : pb.string(forType: .string)
        restore(saved, ifStill: pb.changeCount)
        guard let selected, !selected.isEmpty else { onToast(.message("selection.pin.in.out", "Select text", "Then try again")); return nil }
        let names = Prefs.shared.names.joined(separator: ", ")
        let out = await helper?.send("<names>\(names)</names>\n<instruction>\(instruction)</instruction>\n<text>\n\(selected)\n</text>", timeout: 20 + Double(selected.count) / 200)
        if out == nil { onToast(.message("wand.and.stars", "Edit", "Didn’t work")) }
        return out
    }

    /// Rough kind of place the text is going. Only this word is sent to Haiku, never the app or window title.
    private static func currentPlace() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "" }
        let id = (app.bundleIdentifier ?? "").lowercased()
        var hint = id
        if ["chrome", "safari", "firefox", "edgemac", "browser", "arc"].contains(where: id.contains) {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.1)
            var w: CFTypeRef?, t: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &w) == .success, let w,
               AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success { hint = (t as? String ?? "").lowercased() }
        }
        let kinds = [("chat", ["whatsapp", "messages", "mobilesms", "telegram", "slack", "discord", "messenger", "instagram"]),
                     ("email", ["mail", "outlook", "spark"]),
                     ("code", ["terminal", "iterm", "ghostty", "warp", "vscode", "cursor", "xcode", "claude"]),
                     ("document", ["notes", "word", "pages", "docs", "notion"])]
        return kinds.first { $0.1.contains(where: hint.contains) }?.0 ?? ""
    }

    func insert(_ s: String) async {
        let pb = NSPasteboard.general
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
            pb.clearContents(); pb.setString(s, forType: .string)
            onToast(.message("doc.on.clipboard.fill", "Copied", "Press ⌘V"))
            return
        }
        let saved = saveClipboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(s, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))   // clipboard managers skip this
        pb.writeObjects([item])
        let ours = pb.changeCount
        await command(kVK_ANSI_V)
        log.notice("pasted into \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?", privacy: .public)")
        try? await Task.sleep(for: .milliseconds(500))
        restore(saved, ifStill: ours)
    }

    /// Pastes something from the clipboard history and leaves it on the clipboard.
    func paste(_ c: ClipboardHistory.Clip) async {
        let pb = NSPasteboard.general
        holdClipboard(true)
        pb.clearContents()
        if let t = c.text { pb.setString(t, forType: .string) } else if let i = c.image { pb.writeObjects([i]) }
        holdClipboard(false)
        await command(kVK_ANSI_V)
    }

    func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last, forType: .string)
    }
}

/// Captures the default input and converts it to the model's format. Its tap runs on an audio thread.
final class Microphone: @unchecked Sendable {
    let input: AsyncStream<AnalyzerInput>
    private let engine = AVAudioEngine()
    private let feed: AsyncStream<AnalyzerInput>.Continuation
    private var stopped = false, live = true

    /// Plays a recording in at the speed it was spoken.
    init(file: URL, format: AVAudioFormat, level: @escaping @Sendable (CGFloat) -> Void) throws {
        (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        live = false
        let f = try AVAudioFile(forReading: file)
        guard let all = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              let conv = AVAudioConverter(from: f.processingFormat, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(f.length) * format.sampleRate / f.processingFormat.sampleRate) + 64)
        else { throw CocoaError(.fileReadUnknown) }
        try f.read(into: all)
        var used = false
        conv.convert(to: out, error: nil) { _, status in
            if used { status.pointee = .endOfStream; return nil }
            used = true; status.pointee = .haveData; return all
        }
        let feed = feed, step = Int(format.sampleRate / 20), size = Int(format.streamDescription.pointee.mBytesPerFrame)
        let loud = Int(f.processingFormat.sampleRate / 20)
        Task.detached {
            for (n, at) in stride(from: 0, to: Int(out.frameLength), by: step).enumerated() {
                let count = min(step, Int(out.frameLength) - at)
                guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
                b.frameLength = AVAudioFrameCount(count)
                memcpy(b.mutableAudioBufferList.pointee.mBuffers.mData!, out.audioBufferList.pointee.mBuffers.mData! + at * size, count * size)
                feed.yield(AnalyzerInput(buffer: b))
                if let c = all.floatChannelData?[0], (n + 1) * loud <= Int(all.frameLength) {
                    var sum: Float = 0
                    for i in n * loud..<(n + 1) * loud { sum += c[i] * c[i] }
                    level(CGFloat(min(1, (sum / Float(loud)).squareRoot() * 6)))
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    init(format: AVAudioFormat, level: @escaping @Sendable (CGFloat) -> Void) throws {
        (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let native = engine.inputNode.outputFormat(forBus: 0)
        guard native.sampleRate > 0, let conv = AVAudioConverter(from: native, to: format) else { throw CocoaError(.featureUnsupported) }
        conv.primeMethod = .none
        let feed = feed
        engine.inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(native.sampleRate / 20), format: native) { b, _ in
            let room = AVAudioFrameCount(Double(b.frameLength) * format.sampleRate / native.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
            var used = false
            conv.convert(to: out, error: nil) { _, status in
                if used { status.pointee = .noDataNow; return nil }
                used = true; status.pointee = .haveData; return b
            }
            if out.frameLength > 0 { feed.yield(AnalyzerInput(buffer: out)) }
            if let d = b.floatChannelData?[0], b.frameLength > 0 {
                var sum: Float = 0
                for i in 0..<Int(b.frameLength) { sum += d[i] * d[i] }
                let db = 20 * log10(max(1e-6, (sum / Float(b.frameLength)).squareRoot()))
                level(CGFloat(min(1, max(0, (db + 55) / 40))))
            }
        }
        engine.prepare()
        try engine.start()
    }
    func stop() {
        guard !stopped else { return }
        stopped = true
        if live {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        feed.finish()
    }
}

/// A global shortcut. Carbon's API needs no permissions, unlike a keyboard monitor.
@MainActor
final class HotKey {
    private static var live: [UInt32: HotKey.Actions] = [:]
    private static var nextID: UInt32 = 1
    private static var installed = false
    private struct Actions { let down: () -> Void, up: () -> Void }
    private let id: UInt32
    private var ref: EventHotKeyRef?

    init(key: Int, modifiers: Int, down: @escaping () -> Void, up: @escaping () -> Void) {
        id = Self.nextID; Self.nextID += 1
        Self.install()
        Self.live[id] = Actions(down: down, up: up)
        let err = RegisterEventHotKey(UInt32(key), UInt32(modifiers), EventHotKeyID(signature: 0x50524348, id: id),
                                      GetApplicationEventTarget(), 0, &ref)
        if err != noErr { log.error("shortcut \(key, privacy: .public) unavailable, \(err, privacy: .public)") }
    }
    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        let id = id
        Task { @MainActor in Self.live[id] = nil }
    }
    private static func install() {
        guard !installed else { return }
        installed = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
            var hk = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let down = GetEventKind(e) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated {
                let a = HotKey.live[hk.id]
                down ? a?.down() : a?.up()
            }
            return noErr
        }, 2, &specs, nil, nil)
    }
}

struct DictationView: View {
    private var hint: String {
        switch dictation.mode {
        case .type: "Listening…"
        case .ask: "Ask Claude anything…"
        case .edit: "How should I change the selected text?"
        case .note: "Speak your note…"
        }
    }
    @ObservedObject var dictation: Dictation
    let notch: CGSize
    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notch.height)
            HStack(spacing: 14) {
                Group {
                    if dictation.phase == .finishing { Spark().frame(width: 22, height: 22) }
                    else { LevelBars(level: dictation.level) }
                }.frame(width: 34, height: 26)
                Text(dictation.text.isEmpty ? hint : dictation.text)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(dictation.text.isEmpty ? .secondary : .primary)
                    .lineLimit(2).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(.easeOut(duration: 0.12), value: dictation.text)
                Button(action: dictation.stop) {
                    Image(systemName: dictation.phase == .finishing ? "ellipsis" : "stop.fill").font(.system(size: 11))
                        .frame(width: 28, height: 28).background(.white.opacity(0.16), in: Circle())
                }.buttonStyle(Press()).accessibilityLabel("Stop dictation")
            }
            .padding(.horizontal, 28).frame(maxHeight: .infinity)
        }
    }
}

struct LevelBars: View {
    let level: CGFloat
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array([0.45, 0.75, 1, 0.7, 0.4].enumerated()), id: \.offset) { _, w in
                Capsule().fill(.red).frame(width: 4, height: 4 + 22 * level * w)
            }
        }
        .animation(.easeOut(duration: 0.1), value: level)
    }
}
