import AppKit
import ShowCore
import SwiftUI

@main
struct WLEDShowApp: App {
    @StateObject private var c = ShowController()
    init() { NSApplication.shared.setActivationPolicy(.regular) }   // needed when launched via `swift run`

    var body: some Scene {
        WindowGroup("wLED Music Show", id: "main") {
            MainView().environmentObject(c).frame(minWidth: 960, minHeight: 640)
        }
        Settings { SettingsView().environmentObject(c) }
        MenuBarExtra {
            MenuBarContent().environmentObject(c)
        } label: {
            Image(systemName: c.running ? "light.beacon.max.fill" : "light.beacon.min")
        }
    }
}

struct MainView: View {
    @EnvironmentObject var c: ShowController

    var body: some View {
        TabView {
            WebPage().tabItem { Label("Live", systemImage: "sparkles") }
            DevicesView(discovery: c.discovery).tabItem { Label("Appareils", systemImage: "lightbulb.led") }
            Room3DView(positions: c.layout.positions, colors: c.colors)
                .tabItem { Label("Salle 3D", systemImage: "cube.transparent") }
            AnalysisTab().tabItem { Label("Analyse", systemImage: "waveform.path.ecg") }
        }
        .sheet(isPresented: $c.showOnboarding) { OnboardingView().environmentObject(c) }
    }
}

struct ZonePreviews: View {
    @EnvironmentObject var c: ShowController

    var body: some View {
        let layout = c.layout
        VStack(alignment: .leading, spacing: 4) {
            Text("Vue du plafond").font(.caption2).foregroundStyle(.secondary)
            CeilingPreview(positions: layout.positions, colors: c.colors).frame(height: 150)
            ForEach(Array(layout.zones.enumerated()), id: \.element.id) { i, z in
                Text(z.name).font(.caption2).foregroundStyle(.secondary)
                LEDStrip(colors: i < layout.ranges.count && c.colors.count == layout.positions.count ? Array(c.colors[layout.ranges[i]]) : [])
                    .frame(height: 14)
            }
        }
    }
}

/// Top view of every LED at its place in the room.
struct CeilingPreview: View {
    let positions: [SIMD3<Float>]
    let colors: [RGB]
    var body: some View {
        Canvas { ctx, size in
            guard colors.count == positions.count else { return }
            let r: CGFloat = 2.5
            for (p, col) in zip(positions, colors) where max(col.x, col.y, col.z) > 0.02 {
                let x = CGFloat(p.x) * size.width, y = CGFloat(p.y) * size.height
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(col.color))
            }
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct LEDStrip: View {
    let colors: [RGB]
    var body: some View {
        Canvas { ctx, size in
            guard !colors.isEmpty else { return }
            let step = max(1, colors.count / 600)
            let n = colors.count / step
            let w = size.width / CGFloat(n)
            for i in 0..<n {
                ctx.fill(Path(CGRect(x: CGFloat(i) * w, y: 0, width: max(1, w - 0.5), height: size.height)),
                         with: .color(colors[i * step].color))
            }
        }
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 4))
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
            .frame(height: 7)
        }
    }
}

// MARK: - Analysis tab

struct AnalysisTab: View {
    @EnvironmentObject var c: ShowController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AnalysisChart(history: c.history).frame(minHeight: 280)
            Form {
                Toggle("Enregistrer les sessions (beats, sections, retours) pour régler l'analyse", isOn: $c.recordSessions)
                HStack {
                    Text("Sensibilité aux drops : \(c.dropBias < 1 ? "plus sensible" : c.dropBias > 1 ? "plus stricte" : "standard") (×\(c.dropBias, specifier: "%.2f"))")
                    Spacer()
                    Button("Réinitialiser") { c.resetDropBias() }
                }
                Text("« DROP ! » quand un drop est raté et « Pas un drop » quand il est détecté à tort : l'app ajuste ses seuils.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Les sessions live gardent aussi l'audio (.caf) et tes « DROP ! » / « Pas un drop » (.labels) : `swift run -c release ShowEval <dossier>` mesure la détection sur tes vrais sets.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Ouvrir le journal de l'app") { NSWorkspace.shared.activateFileViewerSelecting([ShowController.logURL]) }
                Button("Ouvrir le dossier des sessions") {
                    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("wLED Music Show/Sessions", isDirectory: true)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                }
            }
            .formStyle(.grouped)
        }
        .padding()
    }
}

// MARK: - Menu bar

struct MenuBarContent: View {
    @EnvironmentObject var c: ShowController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(c.running ? "\(c.music.section.rawValue) · \(Int(c.music.bpm.rounded())) BPM" : "Show arrêté")
        Button(c.running ? "Arrêter le show" : "Lancer le show") { Task { await c.toggle() } }
        Divider()
        ForEach([ShowAction.drop, .blackout, .strobe, .tap]) { a in Button(a.label) { c.perform(a) } }
        Divider()
        Button("Ouvrir la fenêtre") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("Quitter") { NSApp.terminate(nil) }
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    @EnvironmentObject var c: ShowController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Bienvenue dans wLED Music Show").font(.title.bold())
            step("waveform", "Audio du Mac",
                 "Au premier lancement du show, macOS demande l'autorisation d'enregistrer l'audio. Elle ne concerne que le son (pas l'écran) et n'est demandée qu'une fois.",
                 "Privacy_AudioCapture")
            step("network", "Réseau local", "Nécessaire pour trouver et piloter tes WLED. Accepte la demande quand elle apparaît.", "Privacy_LocalNetwork")
            step("mic", "Micro (optionnel)", "Uniquement pour la calibration automatique de la latence.", "Privacy_Microphone")
            tip("lightbulb", "Tes bandes LED",
                "Appareils › ta zone WLED › « Bandes sur ce câble DATA » : choisis le nombre de bandes, celle que tu règles s'allume en rouge au plafond.")
            tip("play.circle", "Essayer sans musique", "Live › « Démo » (source Fichier audio) : 2 min de set DJ (montée, faux drop, drop, transition) pour voir les effets.")
            HStack {
                Spacer()
                Button("C'est parti") { c.onboarded = true; dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(28)
        .frame(width: 520)
    }

    private func tip(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).bold()
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func step(_ icon: String, _ title: String, _ text: String, _ pane: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).bold()
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Ouvrir les réglages") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }
                .buttonStyle(.link)
            }
        }
    }
}
