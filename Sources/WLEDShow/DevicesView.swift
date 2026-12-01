import ShowCore
import SwiftUI

struct DevicesView: View {
    @EnvironmentObject var c: ShowController
    @ObservedObject var discovery: WLEDDiscovery   // nested ObservableObject: observed directly so the list refreshes
    @State private var selection: UUID?
    @State private var setupName = ""

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                SwiftUI.Section("Détectés sur le réseau") {
                    if discovery.found.isEmpty {
                        Label(discovery.searching ? "Recherche des WLED…" : "Aucun WLED trouvé", systemImage: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(discovery.found) { f in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(f.name).bold()
                                Text("\(f.host) · \(f.ledCount) LEDs\(f.rgbw ? " · RGBW" : "")\(f.matrixWidth > 0 ? " · matrice" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if c.zones.contains(where: { $0.host == f.host }) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else {
                                Button("Ajouter") { c.add(f) }
                            }
                        }
                    }
                }
                SwiftUI.Section("Zones du show") {
                    ForEach(c.zones) { z in
                        VStack(alignment: .leading) {
                            Text(z.name).bold().foregroundStyle(z.enabled ? .primary : .secondary)
                            Text("\(z.kind.rawValue) · \(z.role.rawValue)\(c.deviceStatus[z.id].map { " · \($0)" } ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(z.id)
                    }
                }
                SwiftUI.Section("Configurations") {
                    ForEach(c.setups.keys.sorted(), id: \.self) { name in
                        HStack {
                            Text(name)
                            Spacer()
                            Button("Charger") { c.loadSetup(name) }
                            Button(role: .destructive) { c.setups[name] = nil } label: { Image(systemName: "trash") }
                        }
                    }
                    HStack {
                        TextField("Nom (ex. Salon)", text: $setupName)
                        Button("Enregistrer") { c.saveSetup(setupName); setupName = "" }.disabled(setupName.isEmpty)
                    }
                }
            }
            .frame(minWidth: 320)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Menu("Ajouter une zone") {
                        ForEach(OutputKind.allCases) { k in Button(k.rawValue) { c.addZone(k); selection = c.zones.last?.id } }
                    }
                    Button("Tester") { Task { await c.checkDevices() } }
                    Spacer()
                    Toggle("Audio sync WLED", isOn: $c.audioSync)
                        .help("Envoie aussi l'analyse en « audio sync » (UDP 11988) : les effets son-réactifs intégrés de WLED la suivent.")
                }
                .padding(8)
            }

            if let i = c.zones.firstIndex(where: { $0.id == selection }) {
                ZoneEditor(zone: $c.zones[i], onDelete: { c.zones.remove(at: i); selection = nil },
                           onSplit: { n, up, serp in
                               let parts = c.zones[i].split(into: n, firstUp: up, serpentine: serp)
                               c.zones.replaceSubrange(i...i, with: parts)
                               selection = parts.first?.id
                           })
                    .frame(minWidth: 380)
            } else {
                Text("Sélectionne une zone pour la régler.\nPlace chaque bande dans la pièce : les ondes de choc et balayages traversent alors la salle.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct ZoneEditor: View {
    @Binding var zone: Zone
    let onDelete: () -> Void
    let onSplit: (Int, Bool, Bool) -> Void
    @State private var strips = 3
    @State private var firstUp = true
    @State private var serpentine = true

    var body: some View {
        Form {
            SwiftUI.Section("Zone") {
                TextField("Nom", text: $zone.name)
                Toggle("Active", isOn: $zone.enabled)
                Picker("Rôle", selection: $zone.role) { ForEach(ZoneRole.allCases) { Text($0.rawValue).tag($0) } }
                Picker("Sortie", selection: $zone.kind) { ForEach(OutputKind.allCases) { Text($0.rawValue).tag($0) } }
                TextField(zone.kind == .wled ? "IP du WLED" : "IP du nœud DMX", text: $zone.host)
            }
            if zone.kind == .wled {
                SwiftUI.Section("LEDs") {
                    Stepper("LEDs : \(zone.ledCount)", value: $zone.ledCount, in: 1...4000)
                    Stepper("Première LED : \(zone.offset)", value: $zone.offset, in: 0...4000)
                        .help("Pour découper un même WLED en plusieurs zones")
                    Toggle("RGBW (LED blanche dédiée)", isOn: $zone.rgbw)
                    Stepper("Matrice 2D, largeur : \(zone.matrixWidth == 0 ? "non" : "\(zone.matrixWidth)")", value: $zone.matrixWidth, in: 0...256)
                }
                SwiftUI.Section("Découper en bandes (plusieurs bandes sur un même câble DATA)") {
                    Stepper("Bandes : \(strips) (\(zone.ledCount / max(1, strips)) LEDs chacune)", value: $strips, in: 2...12)
                    Picker("Première bande (côté alimentation)", selection: $firstUp) {
                        Text("Monte").tag(true); Text("Descend").tag(false)
                    }.pickerStyle(.segmented)
                    Toggle("Câblées en S (le sens alterne d'une bande à l'autre)", isOn: $serpentine)
                    Text("Chaque bande devient une zone, placée verticalement côte à côte. Règle ensuite le rôle et la position de chacune ; si une bande a un nombre de LEDs différent, corrige « LEDs » et « Première LED ».")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Découper en \(strips) bandes") { onSplit(strips, firstUp, serpentine) }
                }
            } else {
                SwiftUI.Section("DMX") {
                    Stepper("Projecteurs : \(zone.ledCount)", value: $zone.ledCount, in: 1...170)
                    Stepper("Univers : \(zone.universe)", value: $zone.universe, in: 0...32767)
                    Stepper("Canal de départ : \(zone.startChannel)", value: $zone.startChannel, in: 1...512)
                    TextField("Canaux par projecteur", text: $zone.layout)
                    Text("R G B W = couleurs, D = dimmer, S = strobe, P/T = pan/tilt (lyres), F = machine à fumée (drops), - = inutilisé. Ex. « DRGBS », « PTDRGBW ».")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Canal blanc (W)", isOn: $zone.rgbw)
                }
            }
            SwiftUI.Section("Position dans la pièce (0 = gauche/devant/sol, 1 = droite/fond/plafond)") {
                point("Début", $zone.start)
                point("Fin", $zone.end)
            }
            Button("Supprimer la zone", role: .destructive, action: onDelete)
        }
        .formStyle(.grouped)
    }

    private func point(_ name: String, _ p: Binding<SIMD3<Float>>) -> some View {
        VStack(alignment: .leading) {
            Text(name).bold()
            Slider(value: p.x, in: 0...1) { Text("Largeur") }
            Slider(value: p.y, in: 0...1) { Text("Profondeur") }
            Slider(value: p.z, in: 0...1) { Text("Hauteur") }
        }
    }
}

struct ControlsView: View {
    @EnvironmentObject var c: ShowController
    @State private var colors: [Color] = []

    var body: some View {
        Form {
            SwiftUI.Section("Raccourcis clavier globaux (⌃⌥ + lettre, même quand l'app est en arrière-plan)") {
                Toggle("Activer", isOn: $c.hotkeysEnabled)
                ForEach(ShowAction.allCases) { a in LabeledContent(a.label, value: "⌃⌥\(a.key)") }
            }
            SwiftUI.Section("Contrôleur MIDI (pads + horloge MIDI pour caler le tempo sur un logiciel DJ)") {
                Toggle("Activer", isOn: $c.midiEnabled)
                ForEach(ShowAction.allCases) { a in
                    HStack {
                        Text(a.label)
                        Spacer()
                        Text(c.midiMap.first { $0.value == a }.map { $0.key >= 128 ? "CC \($0.key - 128)" : "Note \($0.key)" } ?? "—")
                            .foregroundStyle(.secondary)
                        Button(c.midiLearn == a ? "Appuie sur un pad…" : "Apprendre") { c.midiLearn = a }
                    }
                }
            }
            SwiftUI.Section("OSC (TouchOSC, logiciels VJ…)") {
                Toggle("Activer", isOn: $c.oscEnabled)
                Stepper("Port UDP : \(c.oscPort)", value: $c.oscPort, in: 1024...65535)
                Text("/show/tap · /show/drop · /show/notDrop · /show/blackout · /show/strobe · /show/freeze · /show/palette · /show/bpm <f> · /show/brightness <0…1> · /show/start · /show/stop")
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            SwiftUI.Section("Couleurs") {
                Toggle("Palette tirée de la pochette (fichiers audio)", isOn: $c.useArtwork)
                Toggle("Palette personnalisée (remplace l'ambiance détectée)", isOn: $c.useCustomPalette)
                if c.useCustomPalette {
                    HStack {
                        ForEach(colors.indices, id: \.self) { i in
                            ColorPicker("", selection: Binding(get: { colors[i] }, set: { colors[i] = $0; c.customPalette = colors.map(RGB.init) }))
                                .labelsHidden()
                        }
                    }
                }
            }
            SwiftUI.Section("Application") {
                Toggle("Lancer à l'ouverture de session", isOn: Binding(get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
                Button("Revoir l'accueil et les autorisations") { c.showOnboarding = true }
            }
        }
        .formStyle(.grouped)
        .onAppear { colors = c.customPalette.map(\.color) }
    }
}
