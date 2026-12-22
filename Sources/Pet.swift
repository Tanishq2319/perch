import SwiftUI
import AppKit

/// A small cat that lives in the notch and reacts to what the Mac is doing.
struct Pet: NSViewRepresentable {
    enum Mood { case sleep, awake, dance, work, panic }
    let mood: Mood
    func makeNSView(context _: Context) -> PetView { PetView() }
    func updateNSView(_ v: PetView, context _: Context) { v.mood = mood }
}

final class PetView: NSView {
    var mood = Pet.Mood.awake { didSet { if mood != oldValue { apply() } } }
    private let cat = CALayer(), head = CAShapeLayer(), eyes = [CAShapeLayer(), CAShapeLayer()], nose = CAShapeLayer(), zed = CATextLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        cat.bounds = CGRect(x: 0, y: 0, width: 22, height: 20)
        cat.anchorPoint = CGPoint(x: 0.5, y: 0.1)
        var p = CGPath(roundedRect: CGRect(x: 2, y: 1, width: 18, height: 13), cornerWidth: 6, cornerHeight: 6, transform: nil)
        for (x, d) in [(4.0, 1.0), (18.0, -1.0)] {   // ears
            let ear = CGMutablePath()
            ear.addLines(between: [CGPoint(x: x - d, y: 9), CGPoint(x: x, y: 18), CGPoint(x: x + 6 * d, y: 12.5)])
            ear.closeSubpath()
            p = p.union(ear)
        }
        head.path = p
        cat.addSublayer(head)
        for (i, e) in eyes.enumerated() {
            e.bounds = CGRect(x: 0, y: 0, width: 3, height: 4)
            e.position = CGPoint(x: i == 0 ? 7.5 : 14.5, y: 8)
            cat.addSublayer(e)
        }
        nose.path = CGPath(ellipseIn: CGRect(x: 10, y: 4.4, width: 2, height: 1.5), transform: nil)
        nose.fillColor = NSColor.systemPink.cgColor
        cat.addSublayer(nose)
        zed.string = "z"; zed.fontSize = 8; zed.contentsScale = 2
        zed.foregroundColor = NSColor.white.withAlphaComponent(0.7).cgColor
        zed.frame = CGRect(x: 19, y: 10, width: 8, height: 10)
        cat.addSublayer(zed)
        layer?.addSublayer(cat)
    }
    required init?(coder _: NSCoder) { fatalError() }
    override func layout() { super.layout(); cat.position = CGPoint(x: bounds.midX, y: bounds.midY - 8); apply() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }

    private func loop(_ l: CALayer, _ key: String, _ values: [Any], _ duration: Double, times: [NSNumber]? = nil) {
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values; a.duration = duration; a.keyTimes = times; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
        l.add(a, forKey: key)
    }
    private func apply() {
        guard window != nil else { return }
        ([cat, zed] + eyes).forEach { $0.removeAllAnimations() }
        head.fillColor = (mood == .panic ? NSColor.systemRed : NSColor(red: 0.96, green: 0.67, blue: 0.36, alpha: 1)).cgColor
        zed.isHidden = mood != .sleep
        for e in eyes {
            e.path = mood == .sleep ? CGPath(rect: CGRect(x: 0, y: 1, width: 3, height: 1), transform: nil)
                : CGPath(ellipseIn: mood == .panic ? CGRect(x: -0.5, y: -0.5, width: 4, height: 5) : e.bounds, transform: nil)
            e.fillColor = NSColor.black.cgColor
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let up = "transform.translation.y", turn = "transform.rotation"
        switch mood {
        case .sleep:
            loop(cat, "transform.scale.y", [1, 0.93, 1], 3.2)
            loop(zed, up, [0, 4, 0], 3.2); loop(zed, "opacity", [0, 1, 0], 3.2)
        case .awake: loop(cat, turn, [0, 0.1, 0, -0.1, 0], 5)
        case .dance: loop(cat, up, [0, 3, 0, 3, 0], 0.96); loop(cat, turn, [-0.22, 0.22, -0.22], 0.96)
        case .work: loop(cat, up, [0, 1.2, 0], 0.32)
        case .panic: loop(cat, "transform.translation.x", [-1.5, 1.5, -1.5], 0.14)
        }
        if mood != .sleep { eyes.forEach { loop($0, "transform.scale.y", [1, 1, 0.1, 1], 3.6, times: [0, 0.94, 0.97, 1]) } }
    }
}
