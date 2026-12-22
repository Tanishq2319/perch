import SwiftUI
import ServiceManagement

@MainActor
final class Prefs: ObservableObject {
    static let shared = Prefs()
    @AppStorage("words") var words = ""
    @AppStorage("sites") var sites = ""
    @AppStorage("vercel") var vercel = true
    @AppStorage("hud") var hud = true
    @AppStorage("pet") var pet = true
    @AppStorage("clipboard") var clipboard = true
    @AppStorage("realBars") var realBars = false

    var names: [String] { Self.lines(words) }
    var siteURLs: [URL] {
        Self.lines(sites).compactMap { URL(string: $0.contains("://") ? $0 : "https://\($0)") }.filter { $0.host != nil }
    }
    private static func lines(_ s: String) -> [String] {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    static func show(_ model: NotchModel) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 620), styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Perch Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(sources: model.alerts.sources, approvals: model.approvals))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var prefs = Prefs.shared
    let sources: [AlertSource]
    @ObservedObject var approvals: Approvals
    @State private var atLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                area($prefs.words, height: 84)
            } header: { Text("Names and words") } footer: { Text("One per line. Dictation listens for these and spells them this way.") }

            Section("Shortcuts") {
                LabeledContent("Dictate", value: "Hold fn")
                LabeledContent("Ask Claude", value: "Hold fn + control")
                LabeledContent("Edit the selected text", value: "Hold fn + shift")
                LabeledContent("Save a note", value: "Hold fn + option")
            }

            Section("Notch") {
                Toggle("Open at login", isOn: Binding(get: { atLogin }, set: { on in
                    if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    atLogin = SMAppService.mainApp.status == .enabled
                }))
                Toggle("Show the pet", isOn: $prefs.pet)
                Toggle("Show volume and brightness in the notch", isOn: $prefs.hud)
                Toggle("Keep clipboard history until Perch quits", isOn: $prefs.clipboard)
                Toggle("Move the music bars with the real sound", isOn: $prefs.realBars)
                if prefs.realBars {
                    Text("macOS asks for permission to hear system audio, and shows its recording indicator while music plays. Nothing is recorded.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("Answer permission requests from the notch", isOn: Binding(get: { approvals.isInstalled }, set: { approvals.setInstalled($0) }))
                if let e = approvals.problem { Text(e).font(.caption).foregroundStyle(.red) }
            } header: { Text("Claude Code") } footer: { Text("Adds one hook to ~/.claude/settings.json. Turning this off removes it.") }

            Section {
                area($prefs.sites, height: 96)
                Toggle("Tell me when a Vercel deploy fails", isOn: $prefs.vercel)
            } header: { Text("Websites to watch") } footer: { Text("One address per line, checked every 2 minutes.") }

            ForEach(Array(sources.enumerated()), id: \.offset) { $0.element.settings }
        }
        .formStyle(.grouped).frame(width: 520, height: 620)
    }
    private func area(_ t: Binding<String>, height: CGFloat) -> some View {
        TextEditor(text: t).font(.system(size: 13)).frame(height: height).scrollContentBackground(.hidden)
    }
}
