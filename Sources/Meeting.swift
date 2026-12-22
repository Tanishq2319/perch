import AppKit
import SwiftUI
import Speech
import AVFoundation
import CoreAudio
import Accelerate

/// Everything the Mac is playing, as audio buffers on a background queue.
final class SystemAudio: @unchecked Sendable {
    private var tap = AudioObjectID(0), device = AudioObjectID(0), proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "perch.system-audio")
    let format: AVAudioFormat

    init(_ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        func check(_ s: OSStatus) throws { if s != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(s)) } }
        let d = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        d.isPrivate = true
        d.name = "Perch"
        try check(AudioHardwareCreateProcessTap(d, &tap))
        guard var asbd = Volume.get(tap, Volume.address(kAudioTapPropertyFormat), AudioStreamBasicDescription()), let f = AVAudioFormat(streamDescription: &asbd),
              let out = Volume.string(Volume.device, kAudioDevicePropertyDeviceUID) else { AudioHardwareDestroyProcessTap(tap); throw CocoaError(.featureUnsupported) }
        format = f
        let spec: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Perch", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: out, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: out]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]]
        do {
            try check(AudioHardwareCreateAggregateDevice(spec as CFDictionary, &device))
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, data, _, _, _ in
                if let b = AVAudioPCMBuffer(pcmFormat: f, bufferListNoCopy: data) { handler(b) }
            })
            try check(AudioDeviceStart(device, proc))
        } catch { stop(); throw error }
    }
    func stop() {
        if device != 0 {
            if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
            AudioHardwareDestroyAggregateDevice(device); device = 0
        }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    deinit { stop() }
}

/// Four loudness bands of the system audio, for the music bars.
@MainActor
final class RealBars {
    static let shared = RealBars()
    let views = NSHashTable<BarsView>.weakObjects()
    private(set) var isOn = false
    private var audio: SystemAudio?

    func update(playing: Bool) {
        let want = playing && Prefs.shared.realBars
        guard want != isOn else { return }
        if want {
            let meter = Meter()
            audio = try? SystemAudio { b in
                guard let l = meter.levels(b) else { return }
                Task { @MainActor in RealBars.shared.views.allObjects.forEach { $0.set(l) } }
            }
            isOn = audio != nil
        } else { audio?.stop(); audio = nil; isOn = false }
        views.allObjects.forEach { $0.restart() }
    }

    private final class Meter: @unchecked Sendable {
        private let n = 1024, fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)!
        private lazy var window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        private var samples: [Float] = [], peak: [Float] = [1e-3, 1e-3, 1e-3, 1e-3]
        func levels(_ b: AVAudioPCMBuffer) -> [CGFloat]? {
            guard let d = b.floatChannelData?[0] else { return nil }
            for i in 0..<Int(b.frameLength) { samples.append(d[i * b.stride]) }
            guard samples.count >= 2048 else { return nil }   // about 23 updates a second
            let x = vDSP.multiply(samples.suffix(n), window)
            samples.removeAll(keepingCapacity: true)
            var re = [Float](repeating: 0, count: n / 2), im = re, mag = re
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
                var s = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &s, 1, vDSP_Length(n / 2)) }
                fft.forward(input: s, output: &s)
                vDSP.absolute(s, result: &mag)
            } }
            let hz = Float(b.format.sampleRate) / Float(n)
            return [(60, 200), (200, 800), (800, 3000), (3000, 10000)].enumerated().map { k, r in
                let v = vDSP.mean(mag[max(1, Int(Float(r.0) / hz))...min(n / 2 - 1, Int(Float(r.1) / hz))])
                peak[k] = max(v, peak[k] * 0.995, 1e-3)
                return CGFloat(max(0.15, (v / peak[k]).squareRoot()))
            }
        }
    }
}

/// Writes down a call as it happens and summarizes it at the end. Only text is kept, never the audio.
@MainActor
final class Meeting: ObservableObject {
    @Published private(set) var startedAt: Date?
    @Published private(set) var finishing = false
    @Published private(set) var lastLine = ""
    var show: (Toast) -> Void = { _ in }
    var present: (String, URL?, String?) -> Void = { _, _, _ in }   // title, file, text (nil while busy)
    private var lines: [(Double, String)] = []
    private var stopAll: (() async -> Void)?
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Perch Notes/Meetings", isDirectory: true)

    func toggle(_ d: Dictation) { startedAt == nil ? start(d) : stop() }

    private func start(_ dictation: Dictation) {
        guard startedAt == nil, !finishing else { return }
        startedAt = Date(); lines = []; lastLine = ""
        Task {
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CocoaError(.userCancelled) }
                let t = await dictation.makeTranscriber(live: false)
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw CocoaError(.featureUnsupported) }
                let mic = try Microphone(format: format) { _ in }
                let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
                let box = ConverterBox(to: format)
                let sys = try SystemAudio { b in if let o = box.convert(b) { feed.yield(AnalyzerInput(buffer: o)) } }
                let me = try await listen("Me", mic.input, t, dictation), them = try await listen("Them", input, await dictation.makeTranscriber(live: false), dictation)
                stopAll = { mic.stop(); sys.stop(); feed.finish(); await me(); await them() }
                if startedAt == nil { stop() }
            } catch {
                startedAt = nil
                show(.message("mic.slash.fill", "Meeting notes", "Couldn’t start"))
            }
        }
    }

    private func listen(_ who: String, _ input: AsyncStream<AnalyzerInput>, _ t: SpeechTranscriber, _ d: Dictation) async throws -> () async -> Void {
        let a = d.makeAnalyzer(t)
        let reader = Task { [weak self] in
            for try await r in t.results where r.isFinal {
                let s = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if let self, !s.isEmpty { lines.append((r.range.start.seconds, "\(who): \(s)")); lastLine = s }
            }
        }
        try? await a.setContext(d.context)
        try await a.start(inputSequence: input)
        return { try? await a.finalizeAndFinishThroughEndOfInput(); _ = try? await reader.value }
    }

    func stop() {
        guard let begin = startedAt ?? (stopAll != nil ? Date() : nil) else { return }
        guard let stopAll else { startedAt = nil; return }   // still starting: `start` finishes the job
        self.stopAll = nil; startedAt = nil; finishing = true
        Task {
            await stopAll()
            defer { finishing = false }
            guard !lines.isEmpty else { show(.message("mic.fill", "Meeting notes", "Heard nothing")); return }
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm"
            let title = "Meeting \(f.string(from: begin))", file = Self.folder.appendingPathComponent(title + ".md")
            let transcript = lines.sorted { $0.0 < $1.0 }.map { String(format: "[%d:%02d] ", Int($0.0) / 60, Int($0.0) % 60) + $0.1 }.joined(separator: "\n")
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            // Saved before the summary, so nothing is lost if Haiku cannot be reached.
            try? "# \(title)\n\n## Transcript\n\n\(transcript)\n".write(to: file, atomically: true, encoding: .utf8)
            present(title, file, nil)
            let names = Prefs.shared.names.joined(separator: ", ")
            let sum = await Haiku("meeting-prompt")?.send("<names>\(names)</names>\n<transcript>\n\(transcript)\n</transcript>", timeout: 120)
            if let sum { try? "# \(title)\n\n\(sum)\n\n## Transcript\n\n\(transcript)\n".write(to: file, atomically: true, encoding: .utf8) }
            present(title, file, sum ?? "The summary didn’t work, but the full transcript is saved.")
        }
    }
}

/// Resamples buffers whose format is only known once audio arrives.
final class ConverterBox: @unchecked Sendable {
    private let format: AVAudioFormat
    private var conv: AVAudioConverter?
    init(to f: AVAudioFormat) { format = f }
    func convert(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if conv?.inputFormat != b.format { conv = AVAudioConverter(from: b.format, to: format); conv?.primeMethod = .none }
        guard let conv, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * format.sampleRate / b.format.sampleRate) + 32) else { return nil }
        var used = false
        conv.convert(to: out, error: nil) { _, s in
            if used { s.pointee = .noDataNow; return nil }
            used = true; s.pointee = .haveData; return b
        }
        return out.frameLength > 0 ? out : nil
    }
}
