#if os(macOS)
import AppKit
import ShowCore
import SwiftUI

@main
struct DropsightApp: App {
    @StateObject private var c = ShowController()
    init() {
        ShowController.migrateFromOldName()
        NSApplication.shared.setActivationPolicy(.regular)        // needed when launched via `swift run`
    }

    var body: some Scene {
        WindowGroup("Dropsight", id: "main") {
            MainView().environmentObject(c).frame(minWidth: 960, minHeight: 640).ignoresSafeArea()
        }
        .windowStyle(.hiddenTitleBar)
        MenuBarExtra {
            MenuBarContent().environmentObject(c)
        } label: {
            Image(systemName: c.running ? "light.beacon.max.fill" : "light.beacon.min")
        }
        .commands { ShowCommands(c: c) }
    }
}

/// The window is the control page; only the first-launch permissions sheet stays native.
struct MainView: View {
    @EnvironmentObject var c: ShowController

    var body: some View {
        WebPage()
            .sheet(isPresented: $c.showOnboarding) { OnboardingView().environmentObject(c) }
    }
}

// MARK: - Menu bar

struct MenuBarContent: View {
    @EnvironmentObject var c: ShowController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(c.running ? "\(tr(c.music.section.rawValue)) · \(Int(c.music.bpm.rounded())) BPM" : tr("Show arrêté"))
        Button(c.running ? tr("Arrêter le show") : tr("Lancer le show")) { Task { await c.toggle() } }
        Divider()
        ForEach([ShowAction.drop, .blackout, .strobe, .tap]) { a in Button(tr(a.label)) { c.perform(a) } }
        Divider()
        Button(tr("Ouvrir la fenêtre")) { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button(tr("Quitter")) { NSApp.terminate(nil) }
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    @EnvironmentObject var c: ShowController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Bienvenue dans Dropsight")).font(.title.bold())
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
                Button(tr("C'est parti")) { c.onboarded = true; dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(28)
        .frame(width: 520)
    }

    private func tip(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(tr(title)).bold()
                Text(tr(text)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func step(_ icon: String, _ title: String, _ text: String, _ pane: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(tr(title)).bold()
                Text(tr(text)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(tr("Ouvrir les réglages")) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }
                .buttonStyle(.link)
            }
        }
    }
}
#endif
