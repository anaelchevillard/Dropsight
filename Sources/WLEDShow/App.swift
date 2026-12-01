import AppKit
import ShowCore
import SwiftUI

@main
struct WLEDShowApp: App {
    @StateObject private var c = ShowController()
    init() { NSApplication.shared.setActivationPolicy(.regular) }   // needed when launched via `swift run`
    var body: some Scene {
        WindowGroup("wLED Music Show") {
            ContentView().environmentObject(c).frame(minWidth: 820, minHeight: 560)
        }
    }
}

struct AppItem: Identifiable, Hashable { let id: String; let name: String }

@MainActor
final class ShowController: ObservableObject {
    @Published var apps: [AppItem] = []
    @AppStorage("source") var source = ""                 // "" = whole system
    @AppStorage("host") var host = ""
    @AppStorage("ledCount") var ledCount = 60
    @AppStorage("brightness") var brightness = 0.8 { didSet { applySettings() } }
    @AppStorage("strobe") var strobe = true { didSet { applySettings() } }
    @AppStorage("latencyMs") var latencyMs = 60.0 { didSet { applySettings() } }
    @Published var wledName = ""
    @Published var running = false
    @Published var status = ""
    @Published var music = MusicState()
    @Published var preview: [UInt8] = []

    private let pipeline = ShowPipeline()

    init() {
        pipeline.onUpdate = { [weak self] st, rgb in self?.music = st; self?.preview = rgb }
        pipeline.onStop = { [weak self] e in self?.running = false; self?.status = e.localizedDescription }
        applySettings()
        Task { await refreshApps() }
    }

    func applySettings() { pipeline.set(brightness: brightness, strobe: strobe, latencyMs: latencyMs) }

    func refreshApps() async {
        do {
            apps = try await AudioCapture.runningApps().map { AppItem(id: $0.bundleIdentifier, name: $0.applicationName) }
        } catch {
            status = "Autorise « Enregistrement de l'écran et audio » dans Réglages Système › Confidentialité. (\(error.localizedDescription))"
        }
    }

    func connect() async {
        host = host.trimmingCharacters(in: .whitespaces)
        do {
            let info = try await WLEDInfo.fetch(host: host)
            wledName = info.name
            ledCount = info.leds.count
            status = "Connecté à \(info.name) — \(info.leds.count) LEDs"
        } catch {
            wledName = ""
            status = "WLED injoignable : \(error.localizedDescription)"
        }
        pipeline.configure(host: wledName.isEmpty ? nil : host, ledCount: ledCount)
    }

    func toggle() async {
        if running {
            await pipeline.stop()
            running = false
            status = "Show arrêté"
            return
        }
        pipeline.configure(host: wledName.isEmpty ? nil : host, ledCount: ledCount)
        do {
            try await pipeline.start(bundleID: source.isEmpty ? nil : source)
            running = true
            status = wledName.isEmpty ? "Show en cours (aperçu seulement, WLED non connecté)" : "Show en cours sur \(wledName)"
        } catch {
            status = "Capture audio impossible : \(error.localizedDescription)"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var c: ShowController

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Form {
                Section("Source audio") {
                    Picker("Écouter", selection: $c.source) {
                        Text("Tout le système").tag("")
                        ForEach(c.apps) { Text($0.name).tag($0.id) }
                    }
                    Button("Rafraîchir les apps") { Task { await c.refreshApps() } }
                }
                Section("WLED") {
                    TextField("IP ou nom (ex. 192.168.1.50)", text: $c.host)
                        .onSubmit { Task { await c.connect() } }
                    Button("Connecter") { Task { await c.connect() } }
                    Stepper("LEDs : \(c.ledCount)", value: $c.ledCount, in: 1...4000)
                }
                Section("Show") {
                    Slider(value: $c.brightness, in: 0.05...1) { Text("Luminosité") }
                    Toggle("Stroboscope / flashs blancs", isOn: $c.strobe)
                    Text("⚠︎ Désactive si une personne présente est photosensible.")
                        .font(.caption).foregroundStyle(.secondary)
                    Slider(value: $c.latencyMs, in: 0...300, step: 5) { Text("Avance \(Int(c.latencyMs)) ms") }
                }
                Button(c.running ? "■  Arrêter le show" : "▶  Lancer le show") { Task { await c.toggle() } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .tint(c.running ? .red : .accentColor)
                if !c.status.isEmpty { Text(c.status).font(.callout).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .frame(width: 330)

            Dashboard(m: c.music, preview: c.preview, running: c.running)
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        }
    }
}

struct Dashboard: View {
    let m: MusicState
    let preview: [UInt8]
    let running: Bool

    var sectionColor: Color {
        switch m.section {
        case .drop: .red
        case .buildup: .orange
        case .chorus: .pink
        case .verse: .cyan
        case .breakdown, .intro: .purple
        case .silence: .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(running ? m.section.rawValue.uppercased() : "EN ATTENTE")
                    .font(.system(size: 54, weight: .black, design: .rounded))
                    .foregroundStyle(running ? sectionColor : .gray)
                Spacer()
                VStack(alignment: .trailing) {
                    Text(m.bpm > 0 ? "\(Int(m.bpm.rounded()))" : "—")
                        .font(.system(size: 54, weight: .bold, design: .monospaced))
                    Text("BPM").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(i == m.beatInBar && m.bpm > 0 ? (i == 0 ? Color.white : sectionColor) : Color.white.opacity(0.12))
                        .frame(width: 22, height: 22)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow { Label("Style", systemImage: "music.note.list"); Text(m.style).bold() }
                GridRow { Label("Ambiance", systemImage: "theatermasks"); Text(m.mood.rawValue).bold() }
                GridRow { Label("Tonalité", systemImage: "pianokeys"); Text(m.key).bold() }
            }
            VStack(spacing: 8) {
                Meter(name: "Puissance", v: m.level, color: .white)
                Meter(name: "Basses", v: m.bass, color: .red)
                Meter(name: "Médiums", v: m.mid, color: .green)
                Meter(name: "Aigus", v: m.high, color: .cyan)
            }
            Text("Aperçu LEDs").font(.caption).foregroundStyle(.secondary)
            Canvas { ctx, size in
                let n = preview.count / 3
                guard n > 0 else { return }
                let w = size.width / CGFloat(n)
                for i in 0..<n {
                    let col = Color(red: Double(preview[3 * i]) / 255, green: Double(preview[3 * i + 1]) / 255,
                                    blue: Double(preview[3 * i + 2]) / 255)
                    ctx.fill(Path(CGRect(x: CGFloat(i) * w, y: 0, width: max(1, w - 0.5), height: size.height)), with: .color(col))
                }
            }
            .frame(height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Spacer()
        }
        .foregroundStyle(.white)
    }
}

struct Meter: View {
    let name: String
    let v: Float
    let color: Color
    var body: some View {
        HStack {
            Text(name).font(.caption).frame(width: 70, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.1))
                    Capsule().fill(color).frame(width: g.size.width * CGFloat(min(1, max(0, v))))
                }
            }
            .frame(height: 8)
        }
    }
}
