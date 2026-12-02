#if os(macOS)
import AppKit
import ShowCore
import SwiftUI

/// The Mac's menu bar: the show's controls, the audio source, the library, and the page's tabs.
struct ShowCommands: Commands {
    @ObservedObject var c: ShowController
    @Environment(\.openWindow) private var openWindow

    /// Brings the window up on a tab of the page.
    private func open(_ tab: String) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        WebPage.show(tab)
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(tr("Réglages…")) { open("settings") }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button(tr("Ouvrir un fichier audio…")) { c.chooseFile() }.keyboardShortcut("o")
            Button(tr("Démo")) { c.loadDemo() }
        }
        CommandMenu(tr("Show")) {
            Button(c.running ? tr("Arrêter le show") : tr("Lancer le show")) { Task { await c.toggle() } }
                .keyboardShortcut(.return, modifiers: .command)
            Button(tr("Tout arrêter")) { c.perform(.reset) }.keyboardShortcut(".", modifiers: .command)
            Divider()
            ForEach([ShowAction.flash, .drop, .mega, .notDrop, .tap]) { a in Button(tr(a.label)) { c.perform(a) } }
            Toggle(tr("Strobe"), isOn: Binding(get: { c.isOn(.strobe) }, set: { c.hold(.strobe, $0) }))
            Toggle(tr("Blackout"), isOn: Binding(get: { c.isOn(.blackout) }, set: { c.hold(.blackout, $0) }))
            Toggle(tr("Figer"), isOn: Binding(get: { c.isOn(.freeze) }, set: { c.hold(.freeze, $0) }))
            Divider()
            Picker(tr("Moment"), selection: $c.manualSection) {
                Text(tr("Auto")).tag(ShowCore.Section?.none)
                ForEach(ShowController.moments, id: \.self) { Text(tr($0.rawValue)).tag(Optional($0)) }
            }
            Picker(tr("Couleurs"), selection: $c.manualLook) {
                Text(tr("Auto")).tag(Int?.none)
                Text(tr("Arc-en-ciel")).tag(Optional(ShowEngine.rainbow))
                Text(tr("Blanc")).tag(Optional(ShowEngine.white))
                ForEach(ShowEngine.looks.indices, id: \.self) { Text(tr("Couleurs %@", $0 + 1)).tag(Optional($0)) }
            }
            Picker(tr("Harmonie"), selection: $c.manualHarmony) {
                Text(tr("Auto")).tag(Harmony?.none)
                ForEach(Harmony.allCases, id: \.self) { Text(tr($0.rawValue)).tag(Optional($0)) }
            }
            Button(tr("Autres couleurs")) { c.perform(.palette) }.keyboardShortcut("c", modifiers: [.command, .shift])
            Picker(tr("Ambiance"), selection: Binding(get: { c.ambiance }, set: { if let a = $0 { c.setAmbiance(a) } })) {
                ForEach(Ambiance.allCases) { Text(tr($0.rawValue)).tag(Optional($0)) }
            }
            Divider()
            Button(tr("Tout en auto")) { c.perform(.auto) }.keyboardShortcut("a", modifiers: [.command, .shift])
        }
        CommandMenu(tr("Bibliothèque")) {
            Button(tr("Choisir le dossier de mes morceaux…")) { c.chooseLibrary() }
            Button(tr("Analyser à nouveau")) { c.scanLibrary() }.disabled(c.libraryFolder.isEmpty)
            Button(tr("Voir la bibliothèque")) { open("library") }
        }
        CommandGroup(before: .toolbar) {
            ForEach(Array(zip(["live", "room", "devices", "library", "analysis", "settings"],
                              ["Live", "Salle", "Appareils", "Bibliothèque", "Analyse", "Réglages"]).enumerated()), id: \.offset) { i, p in
                Button(tr(p.1)) { open(p.0) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button(tr("Bienvenue…")) { c.showOnboarding = true; open("live") }
            Button(tr("Ouvrir le journal de l'app")) { NSWorkspace.shared.activateFileViewerSelecting([ShowController.logURL]) }
        }
    }
}
#endif
