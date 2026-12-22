import AppKit
import SwiftUI
import QuickLookThumbnailing

/// Holds on to files until they are removed. Dropped files are referenced, never moved or changed; things that are
/// not files yet (a picture or text from a web page) are saved as a small file of their own.
@MainActor
final class Shelf: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published private(set) var thumbs: [URL: NSImage] = [:]
    private let key = "shelf"
    static let made = Haiku.folder.appendingPathComponent("Shelf", isDirectory: true)

    init() { add((UserDefaults.standard.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0) }) }

    func add(_ urls: [URL]) {
        for u in urls.map(\.standardizedFileURL) where !files.contains(u) && FileManager.default.fileExists(atPath: u.path) {
            files.append(u)
            loadThumb(u)
        }
        save()
    }
    func remove(_ u: URL) {
        files.removeAll { $0 == u }; thumbs[u] = nil; save()
        if u.path.hasPrefix(Self.made.path + "/") { try? FileManager.default.removeItem(at: u) }   // only our own copies
    }
    func clear() { files.forEach(remove) }
    private func save() { UserDefaults.standard.set(files.map(\.path), forKey: key) }

    private func loadThumb(_ u: URL) {
        thumbs[u] = NSWorkspace.shared.icon(forFile: u.path)
        let req = QLThumbnailGenerator.Request(fileAt: u, size: CGSize(width: 64, height: 64), scale: 2, representationTypes: .thumbnail)
        Task {
            if let r = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req), files.contains(u) { thumbs[u] = r.nsImage }
        }
    }

    func airDrop() {
        guard !files.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: files)
    }

    // MARK: Taking a drop

    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL, .URL, .png, .tiff, .string] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    func take(_ pb: NSPasteboard) -> Bool {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            add(urls); return true
        }
        try? FileManager.default.createDirectory(at: Self.made, withIntermediateDirectories: true)
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            for p in promises {
                p.receivePromisedFiles(atDestination: Self.made, options: [:], operationQueue: .init()) { u, error in
                    guard error == nil else { return }
                    Task { @MainActor in withAnimation(.snappy) { self.add([u]) } }
                }
            }
            return true
        }
        if let img = NSImage(pasteboard: pb), let t = img.tiffRepresentation,
           let d = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { return write(d, "Image", "png") }
        if let link = NSURL(from: pb) as URL?, let d = try? PropertyListSerialization.data(fromPropertyList: ["URL": link.absoluteString], format: .xml, options: 0) {
            return write(d, link.host ?? "Link", "webloc")
        }
        if let s = pb.string(forType: .string), !s.isEmpty { return write(Data(s.utf8), "Text", "txt") }
        return false
    }
    private func write(_ d: Data, _ name: String, _ ext: String) -> Bool {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let u = Self.made.appendingPathComponent("\(name) \(f.string(from: Date())).\(ext)")
        guard (try? d.write(to: u)) != nil else { return false }
        add([u]); return true
    }
}

// MARK: - Dropping in

/// Hosts the interface, passes clicks through on the first try, and accepts drops anywhere on the panel.
final class NotchHostingView<V: View>: NSHostingView<V> {
    weak var model: NotchModel?
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    func acceptDrops(_ m: NotchModel) { model = m; registerForDraggedTypes(Shelf.types) }

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { hover(i) }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { hover(i) }
    private func hover(_ i: NSDraggingInfo) -> NSDragOperation {
        guard let model, !(i.draggingSource is DragSourceView) else { return [] }
        if !model.isOpen || model.tab != .shelf { model.open(.shelf) }
        if !model.isDropTarget { withAnimation(.easeOut(duration: 0.15)) { model.isDropTarget = true } }
        return i.draggingSourceOperationMask.contains(.copy) ? .copy : i.draggingSourceOperationMask.intersection([.generic, .link])
    }
    override func draggingExited(_: NSDraggingInfo?) { end() }
    override func draggingEnded(_: NSDraggingInfo) { end() }
    private func end() { withAnimation(.easeOut(duration: 0.15)) { model?.isDropTarget = false } }
    override func prepareForDragOperation(_: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        guard let model else { return false }
        return withAnimation(NotchModel.spring) { model.shelf.take(i.draggingPasteboard) }
    }
}

/// An always-listening strip right behind the notch, where there is nothing to click, so a drag is never missed.
final class DropCatcher: NSView {
    var onDrag: () -> Void = {}
    var onDrop: (NSPasteboard) -> Bool = { _ in false }
    var onHover: () -> Void = {}
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Shelf.types)
        // The app-wide mouse monitor does not see events over our own windows, so this strip reports them itself.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with _: NSEvent) { onHover() }
    override func mouseMoved(with _: NSEvent) { onHover() }
    required init?(coder _: NSCoder) { fatalError() }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        if i.draggingSource is DragSourceView { return [] }
        onDrag(); return .copy
    }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { onDrop(i.draggingPasteboard) }
}

// MARK: - Dragging out

/// Drags one file, or several at once, to any app. Always a copy, so the original stays where it is.
struct DragSource: NSViewRepresentable {
    let urls: [URL], images: [URL: NSImage]
    var open: () -> Void = {}
    func makeNSView(context _: Context) -> DragSourceView { DragSourceView() }
    func updateNSView(_ v: DragSourceView, context _: Context) { v.urls = urls; v.images = images; v.open = open }
}
final class DragSourceView: NSView, NSDraggingSource {
    var urls: [URL] = [], images: [URL: NSImage] = [:], open: () -> Void = {}
    private var down: NSPoint?
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { down = e.locationInWindow; if e.clickCount == 2 { open() } }
    override func mouseUp(with _: NSEvent) { down = nil }
    override func mouseDragged(with e: NSEvent) {
        guard let d = down, hypot(e.locationInWindow.x - d.x, e.locationInWindow.y - d.y) > 4, !urls.isEmpty else { return }
        down = nil
        let p = convert(e.locationInWindow, from: nil)
        let items = urls.enumerated().map { i, u -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: u as NSURL)
            let o = CGFloat(min(i, 4)) * 5
            item.setDraggingFrame(NSRect(x: p.x - 26 + o, y: p.y - 26 - o, width: 52, height: 52),
                                  contents: images[u] ?? NSWorkspace.shared.icon(forFile: u.path))
            return item
        }
        beginDraggingSession(with: items, event: e, source: self).draggingFormation = .pile
    }
    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation { .copy }
}

// MARK: - Tab

struct ShelfTab: View {
    @ObservedObject var shelf: Shelf
    let targeted: Bool
    var body: some View {
        if shelf.files.isEmpty {
            VStack(spacing: 7) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 26)).symbolEffect(.bounce, value: targeted)
                Text(targeted ? "Let go to keep it here" : "Drag files, pictures or text onto the notch").font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(targeted ? .white : .white.opacity(0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(targeted ? 0.6 : 0.2), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        } else {
            HStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shelf.files, id: \.self) { u in
                            ShelfItem(url: u, image: shelf.thumbs[u]) { withAnimation(.snappy) { shelf.remove(u) } }
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                    }
                }
                VStack(spacing: 6) {
                    side("Drag all \(shelf.files.count)", "square.stack.3d.up.fill")
                        .background(Color.accentColor.opacity(0.55), in: Capsule())
                        .overlay(DragSource(urls: shelf.files, images: shelf.thumbs))
                        .accessibilityLabel("Drag all files")
                    Button(action: shelf.airDrop) { side("AirDrop", "airplayaudio").background(.white.opacity(0.12), in: Capsule()) }
                    Button { withAnimation(.snappy) { shelf.clear() } } label: { side("Clear", "xmark").background(.white.opacity(0.12), in: Capsule()) }
                }.buttonStyle(Press())
            }
        }
    }
    private func side(_ name: String, _ icon: String) -> some View {
        Label(name, systemImage: icon).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).frame(width: 104, height: 31)
    }
}

struct ShelfItem: View {
    let url: URL, image: NSImage?, remove: () -> Void
    @State private var hover = false
    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: image ?? NSImage()).resizable().scaledToFit().frame(width: 58, height: 58)
            Text(url.lastPathComponent).font(.system(size: 10.5)).lineLimit(1).truncationMode(.middle)
        }
        .frame(width: 84, height: 96)
        .background(.white.opacity(hover ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(DragSource(urls: [url], images: image.map { [url: $0] } ?? [:]) { NSWorkspace.shared.open(url) })
        .overlay(alignment: .topTrailing) {
            if hover {
                Button(action: remove) { Image(systemName: "xmark.circle.fill").font(.system(size: 15)).padding(4) }
                    .buttonStyle(Press()).accessibilityLabel("Remove from shelf")
            }
        }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
        .help(url.lastPathComponent)
    }
}
