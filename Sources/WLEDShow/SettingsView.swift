import ShowCore
import SwiftUI

/// Everything set once before the party (⌘,): the live window keeps only what moves during a set.
struct SettingsView: View {
    var body: some View {
        TabView {
            RenderSettings().tabItem { Label("Rendu", systemImage: "paintpalette") }
            SyncSettings().tabItem { Label("Synchro", systemImage: "metronome") }
            ControlsView().tabItem { Label("Contrôles", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 620, height: 560)
    }
}

private struct RenderSettings: View {
    @EnvironmentObject var c: ShowController
    var body: some View {
        Form {
            SwiftUI.Section("Intensité") {
                Picker("Profil", selection: $c.profile) { ForEach(Profile.allCases) { Text($0.rawValue).tag($0) } }
                if c.profile == .festival {
                    Label("Festival : strobe jusqu'à 6 flashs/s, au-delà du seuil conseillé de 3/s pour les personnes photosensibles. Préviens tes invités.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Slider(value: $c.gamma, in: 1...3, step: 0.1) { Text("Gamma \(c.gamma, specifier: "%.1f")") }
            }
            SwiftUI.Section("Show automatique") {
                Toggle("Blackout juste avant le drop", isOn: $c.blackoutBeforeDrop)
                Toggle("Ambiance de soirée : mêmes couleurs sur plusieurs morceaux", isOn: $c.nightTheme)
                Toggle("Éteindre les LEDs à l'arrêt (sinon WLED reprend son effet)", isOn: $c.turnOffOnStop)
            }
            SwiftUI.Section("Morceaux") {
                Toggle("Reconnaître le morceau joué (Spotify / Musique)", isOn: $c.recognizeTrack)
                Toggle("Chercher son genre en ligne (envoie titre et artiste à Deezer)", isOn: $c.trackGenreOnline)
                    .disabled(!c.recognizeTrack)
                Text("Le style entendu par l'IA passe avant le genre trouvé en ligne : Deezer ne sert qu'aux 10 premières secondes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SyncSettings: View {
    @EnvironmentObject var c: ShowController
    var body: some View {
        Form {
            SwiftUI.Section("Latence") {
                Slider(value: $c.latencyMs, in: -400...400, step: 5) { Text("Avance \(Int(c.latencyMs)) ms") }
                Text("Négatif = retarder les lumières (enceintes Bluetooth).").font(.caption).foregroundStyle(.secondary)
                Button(c.calibrating ? "Calibration… (écoute les clics)" : "Calibrer automatiquement (micro)") { Task { await c.calibrate() } }
                    .disabled(c.calibrating)
            }
            SwiftUI.Section("Ableton Link (rekordbox : bouton LINK en mode Performance ; Serato, Ableton…)") {
                Toggle("Suivre le tempo et les temps du logiciel DJ", isOn: $c.abletonLink)
                Text("Le tempo affiché passe à « Link » quand un logiciel DJ est connecté sur ce Mac ou le même réseau.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
