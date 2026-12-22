import AppKit
import SwiftUI

/// Now-playing info from any app, plus transport controls.
@MainActor
final class Media: ObservableObject {
    struct Track: Equatable {
        var title = "", artist = "", id = "", bundle = ""
        var duration = 0.0
    }

    @Published private(set) var track: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var tint: Color = .white

    private var elapsed = 0.0
    private var stamp = Date()
    private var process: Process?
    private var stopped = false

    private struct Line: Decodable {
        var active: Bool
        var title, artist, track, bundle, artwork: String?
        var duration, elapsed, timestamp: Double?
        var playing: Bool?
    }

    func start() {
        guard !stopped, let script = Bundle.main.path(forResource: "nowplaying", ofType: "pl"),
              let lib = Bundle.main.path(forResource: "libnowplaying", ofType: "dylib") else { return }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [script, lib]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.start() }
        }
        do { try p.run() } catch { return }
        process = p
        Task { [weak self] in
            for await line in pipe.fileHandleForReading.lineStream() {
                if let l = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)) { self?.apply(l) }
            }
        }
    }

    func stop() { stopped = true; process?.terminate() }

    private func apply(_ l: Line) {
        guard l.active, let title = l.title else {
            if track != nil { track = nil; isPlaying = false; artwork = nil; tint = .white }
            return
        }
        let new = Track(title: title, artist: l.artist ?? "", id: l.track ?? title,
                        bundle: l.bundle ?? "", duration: l.duration ?? 0)
        if new.id != track?.id || new.bundle != track?.bundle { setArtwork(nil, bundle: new.bundle) }
        if new != track { track = new }
        if let b64 = l.artwork, let d = Data(base64Encoded: b64), let img = NSImage(data: d) {
            setArtwork(img, bundle: new.bundle)
        }
        let playing = l.playing ?? false
        if playing != isPlaying { isPlaying = playing }
        elapsed = l.elapsed ?? 0
        stamp = (l.timestamp ?? 0) > 0 ? Date(timeIntervalSince1970: l.timestamp!) : Date()
    }

    private func setArtwork(_ img: NSImage?, bundle: String) {
        if let img {
            artwork = img
            tint = img.vividColor
        } else {
            artwork = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            tint = .white
        }
    }

    func position(at date: Date) -> Double {
        let t = isPlaying ? elapsed + date.timeIntervalSince(stamp) : elapsed
        guard let d = track?.duration, d > 0 else { return max(0, t) }
        return min(max(0, t), d)
    }

    // MARK: Controls (sending commands is still open to every app)

    private typealias SendFn = @convention(c) (Int, NSDictionary?) -> Bool
    private typealias SeekFn = @convention(c) (Double) -> Void
    private static let lib = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)

    private func send(_ command: Int) {
        guard let s = dlsym(Self.lib, "MRMediaRemoteSendCommand") else { return }
        _ = unsafeBitCast(s, to: SendFn.self)(command, nil)
    }

    func toggle() { send(2) }   // the helper reports the new state right back
    func next() { send(4) }
    func previous() { send(5) }

    func seek(to seconds: Double) {
        elapsed = seconds; stamp = Date()
        if let s = dlsym(Self.lib, "MRMediaRemoteSetElapsedTime") {
            unsafeBitCast(s, to: SeekFn.self)(seconds)
        }
        objectWillChange.send()
    }
}

extension NSImage {
    /// The most colourful pixel of a tiny downsample, brightened to read on black.
    var vividColor: Color {
        let n = 12
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return .white }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: NSRect(x: 0, y: 0, width: n, height: n))
        NSGraphicsContext.restoreGraphicsState()
        var best: NSColor?, score: CGFloat = 0
        for x in 0..<n { for y in 0..<n {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            let s = c.saturationComponent * c.brightnessComponent
            if s > score { score = s; best = c }
        } }
        guard let best, score > 0.15 else { return .white }
        return Color(hue: best.hueComponent, saturation: min(best.saturationComponent, 0.75),
                     brightness: max(best.brightnessComponent, 0.9))
    }
}
