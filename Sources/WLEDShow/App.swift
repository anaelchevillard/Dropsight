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
            ShowTab().tabItem { Label("Show", systemImage: "sparkles") }
            DevicesView(discovery: c.discovery).tabItem { Label("Appareils", systemImage: "lightbulb.led") }
            Room3DView(positions: c.layout.positions, colors: c.colors)
                .tabItem { Label("Salle 3D", systemImage: "cube.transparent") }
            AnalysisTab().tabItem { Label("Analyse", systemImage: "waveform.path.ecg") }
            ControlsView().tabItem { Label("Contrôles", systemImage: "slider.horizontal.3") }
        }
        .sheet(isPresented: $c.showOnboarding) { OnboardingView().environmentObject(c) }
    }
}

// MARK: - Show tab

struct ShowTab: View {
    @EnvironmentObject var c: ShowController

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Form {
                SwiftUI.Section("Source audio") {
                    Picker("Écouter", selection: $c.source) {
                        Text("Tout le système").tag("")
                        Text("Fichier audio (analysé à l'avance)").tag("file")
                        Divider()
                        ForEach(c.apps) { a in Text(a.playing ? "♪ \(a.name)" : a.name).tag(a.id) }
                    }
                    if c.source == "file" {
                        Button(c.track == nil ? "Choisir un fichier…" : "Changer de fichier…") { c.chooseFile() }
                        Button("Set de démo") { c.loadDemo() }
                            .help("Un set DJ de synthèse de 2 min (montée, faux drop, drop, transition) pour essayer les effets sans musique")
                        if let p = c.loading { ProgressView(value: p) }
                        if let t = c.track {
                            Text("\(t.title)\(t.artist.isEmpty ? "" : " — \(t.artist)")").bold()
                            if let pal = t.palette { HStack { ForEach(pal.indices, id: \.self) { Circle().fill(pal[$0].color).frame(width: 14) } } }
                        }
                    } else {
                        Button("Rafraîchir la liste") { c.refreshApps() }
                    }
                }
                SwiftUI.Section("Rendu") {
                    Picker("Ambiance", selection: Binding(get: { c.ambiance }, set: { if let a = $0 { c.setAmbiance(a) } })) {
                        Text("—").tag(Ambiance?.none)
                        ForEach(Ambiance.allCases) { Text($0.rawValue).tag(Ambiance?.some($0)) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Intensité", selection: $c.profile) { ForEach(Profile.allCases) { Text($0.rawValue).tag($0) } }
                    if c.profile == .festival {
                        Label("Festival : strobe jusqu'à 6 flashs/s, au-delà du seuil conseillé de 3/s pour les personnes photosensibles. Préviens tes invités.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Slider(value: $c.brightness, in: 0.05...1) { Text("Luminosité") }
                    Slider(value: $c.gamma, in: 1...3, step: 0.1) { Text("Gamma \(c.gamma, specifier: "%.1f")") }
                    Slider(value: $c.darkness, in: 0...1) { Text("Obscurité") } minimumValueLabel: { Text("Pièce éclairée") } maximumValueLabel: { Text("Club dans le noir") }
                    Toggle("Blackout juste avant le drop", isOn: $c.blackoutBeforeDrop)
                    Toggle("Ambiance de soirée : mêmes couleurs sur plusieurs morceaux", isOn: $c.nightTheme)
                    Toggle("Reconnaître le morceau joué (Spotify / Musique)", isOn: $c.recognizeTrack)
                    if c.recognizeTrack {
                        Toggle("Chercher son genre en ligne (envoie titre et artiste à Deezer)", isOn: $c.trackGenreOnline)
                        if !c.nowPlaying.isEmpty { Text(c.nowPlaying).font(.caption).foregroundStyle(.secondary) }
                    }
                    Toggle("Éteindre les LEDs à l'arrêt (sinon WLED reprend son effet)", isOn: $c.turnOffOnStop)
                }
                SwiftUI.Section("Synchronisation") {
                    Slider(value: $c.latencyMs, in: -400...400, step: 5) { Text("Avance \(Int(c.latencyMs)) ms") }
                    Text("Négatif = retarder les lumières (enceintes Bluetooth).").font(.caption).foregroundStyle(.secondary)
                    Button(c.calibrating ? "Calibration… (écoute les clics)" : "Calibrer automatiquement (micro)") { Task { await c.calibrate() } }
                        .disabled(c.calibrating)
                }
                Button(c.running ? "■  Arrêter le show" : "▶  Lancer le show") { Task { await c.toggle() } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .tint(c.running ? .red : .accentColor)
                    .keyboardShortcut(.space, modifiers: [])
                if !c.status.isEmpty { Text(c.status).font(.callout).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .frame(width: 340)

            VStack(spacing: 0) {
                Dashboard().padding(20)
                Desk().padding([.horizontal, .bottom], 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        }
    }
}

struct Dashboard: View {
    @EnvironmentObject var c: ShowController
    var m: MusicState { c.music }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading) {
                    Text(c.running ? m.section.rawValue.uppercased() : "EN ATTENTE")
                        .font(.system(size: 54, weight: .black, design: .rounded))
                        .foregroundStyle(c.running ? m.section.color : .gray)
                    if m.section == .buildup, m.dropETA.isFinite {
                        Text("Drop dans ~\(Int(m.dropETA.rounded())) temps").font(.title3.bold()).foregroundStyle(.orange)
                    }
                    if c.running {
                        HStack(spacing: 10) {
                            Text("Morceau \(m.trackID + 1)").font(.caption.bold())
                            if m.transition > 0.3 { Text("Transition \(Int(m.transition * 100)) %").font(.caption).foregroundStyle(.purple) }
                            if m.time - m.lastFakeDrop < 8 { Text("Faux drop").font(.caption.bold()).foregroundStyle(.red) }
                        }
                    }
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text(m.bpm > 0 ? "\(Int(m.bpm.rounded()))" : "—").font(.system(size: 54, weight: .bold, design: .monospaced))
                    Text("BPM · \(m.tempoSource)").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(i == m.beatInBar && m.bpm > 0 ? (i == 0 ? Color.white : m.section.color) : Color.white.opacity(0.12))
                        .frame(width: 20, height: 20)
                }
                Spacer()
                if let t = c.playerTime, let d = c.playerDuration {
                    Text("\(Self.time(t)) / \(Self.time(d))").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 4) {
                GridRow { Label("Style", systemImage: "music.note.list"); Text(m.style).bold() }
                GridRow { Label("Ambiance", systemImage: "theatermasks"); Text(m.mood.rawValue).bold() }
                GridRow { Label("Tonalité", systemImage: "pianokeys"); Text(m.key).bold() }
                GridRow { Label("Volume perçu", systemImage: "speaker.wave.3"); Text("\(m.loudness, specifier: "%.0f") LUFS").bold() }
            }
            VStack(spacing: 6) {
                Meter(name: "Puissance", v: m.level, color: .white)
                Meter(name: "Basses", v: m.bass, color: .red)
                Meter(name: "Médiums", v: m.mid, color: .green)
                Meter(name: "Aigus", v: m.high, color: .cyan)
                Meter(name: "Voix", v: m.vocals, color: .yellow)
            }
            ZonePreviews()
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
    }

    static func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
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

/// Live lighting desk: tap, drop, blackout, strobe, freeze, palette. ⌃⌥ + letter works everywhere.
struct Desk: View {
    @EnvironmentObject var c: ShowController

    var body: some View {
        HStack(spacing: 16) {
            ForEach(Fader.allCases) { f in
                VStack(alignment: .leading, spacing: 0) {
                    Text(f.rawValue).font(.caption.bold())
                    Slider(value: c.fader(f), in: 0...1)
                }
            }
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
            ForEach(ShowAction.allCases) { a in
                Button { c.perform(a) } label: {
                    VStack(spacing: 2) {
                        Text(a.label).bold()
                        Text("⌃⌥\(a.key)").font(.caption2).opacity(0.6)
                    }
                    .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.bordered)
                .tint(c.isOn(a) ? .orange : a == .drop ? .red : .gray)
                .keyboardShortcut(KeyEquivalent(Character(a.key.lowercased())), modifiers: [.control, .option])
            }
        }
        ManualDesk()
    }
}

/// Hand controls: force the moment, the scene, the colours; colour strobe.
struct ManualDesk: View {
    @EnvironmentObject var c: ShowController
    private let moments: [ShowCore.Section] = [.intro, .verse, .chorus, .buildup, .drop, .breakdown]

    var body: some View {
        let section = c.manualSection ?? c.music.section
        let scenes = ShowEngine.sceneNames(section)
        VStack(alignment: .leading, spacing: 10) {
            Picker("Moment", selection: $c.manualSection) {
                Text("Auto").tag(ShowCore.Section?.none)
                ForEach(moments, id: \.self) { Text($0.rawValue).tag(ShowCore.Section?.some($0)) }
            }
            .pickerStyle(.segmented)
            HStack {
                Picker("Effet (\(section.rawValue))", selection: $c.manualScene) {
                    Text("Auto").tag(Int?.none)
                    ForEach(scenes.indices, id: \.self) { Text(scenes[$0]).tag(Int?.some($0)) }
                }
                .frame(maxWidth: 360)
                Toggle("Strobe en couleur", isOn: $c.colorStrobe)
                    .help("Le bouton Strobe flashe les couleurs du morceau au lieu du blanc froid")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button("Couleurs auto") { c.manualLook = nil }
                        .buttonStyle(.bordered).tint(c.manualLook == nil ? .orange : .gray)
                    ForEach(ShowEngine.looks.indices, id: \.self) { i in
                        let l = ShowEngine.looks[i]
                        Button { c.manualLook = i } label: {
                            HStack(spacing: 0) {
                                ForEach([l.0, l.1, l.2].indices, id: \.self) { k in Rectangle().fill([l.0, l.1, l.2][k].color) }
                            }
                            .frame(width: 42, height: 22)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(c.manualLook == i ? Color.white : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .help("Trio de couleurs \(i + 1)")
                    }
                }
            }
        }
        .padding(.top, 6)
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
            tip("play.circle", "Essayer sans musique", "Show › « Set de démo » : 2 min de set DJ (montée, faux drop, drop, transition) pour voir les effets.")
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
