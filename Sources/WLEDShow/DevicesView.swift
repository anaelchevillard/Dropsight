import ShowCore
import SwiftUI

struct DevicesView: View {
    @EnvironmentObject var c: ShowController
    @ObservedObject var discovery: WLEDDiscovery   // nested ObservableObject: observed directly so the list refreshes
    @State private var selection: UUID?
    @State private var setupName = ""
    @State private var identify = true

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
                            Text("\(z.kind == .wled ? "LEDs \(z.offset)–\(z.offset + z.ledCount - 1)" : z.kind.rawValue) · \(z.role.rawValue)\(c.deviceStatus[z.id].map { " · \($0)" } ?? "")")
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
            .onChange(of: selection) { highlight() }
            .onChange(of: c.zones) { highlight() }
            .onChange(of: identify) { highlight() }
            .onAppear { highlight() }
            .onDisappear { c.identify(nil) }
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
                ZoneEditor(zone: $c.zones[i], selection: $selection, identify: $identify) { c.zones.remove(at: i); selection = nil }
                    .frame(minWidth: 380)
            } else {
                Text("Sélectionne une zone pour la régler.\nPlace chaque bande dans la pièce : les ondes de choc et balayages traversent alors la salle.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

extension DevicesView {
    func highlight() { c.identify(identify ? selection : nil) }
}

struct ZoneEditor: View {
    @EnvironmentObject var c: ShowController
    @Binding var zone: Zone
    @Binding var selection: UUID?
    @Binding var identify: Bool
    let onDelete: () -> Void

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
                strips
                SwiftUI.Section("LEDs") {
                    Toggle("RGBW (LED blanche dédiée)", isOn: $zone.rgbw)
                    Stepper("Matrice 2D, largeur : \(zone.matrixWidth == 0 ? "non" : "\(zone.matrixWidth)")", value: $zone.matrixWidth, in: 0...256)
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
            Button("Supprimer la zone", role: .destructive, action: onDelete)
        }
        .formStyle(.grouped)
    }

    /// All strips on this WLED's DATA cable, in order: pick one, it lights red on the real LEDs.
    private var strips: some View {
        let chain = c.chain(of: zone.id)
        let firstID = chain.first?.id
        return SwiftUI.Section {
            Stepper("Nombre de bandes : \(chain.count)", value: Binding(get: { chain.count }, set: { n in
                c.setStripCount(n, of: zone.id)
                if let f = firstID, !c.zones.contains(where: { $0.id == selection }) { selection = f }
            }), in: 1...12)
            ForEach(Array(chain.enumerated()), id: \.element.id) { i, s in
                Button { selection = s.id } label: {
                    HStack {
                        Circle().fill(s.id == zone.id ? Color.red : Color.secondary.opacity(0.4)).frame(width: 10, height: 10)
                        Text(s.name).bold(s.id == zone.id)
                        Image(systemName: i % 2 == 0 ? "arrow.right" : "arrow.left").foregroundStyle(.secondary)
                        Spacer()
                        Text("LED \(s.offset) → \(s.offset + s.ledCount - 1)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack {
                Text("LEDs de « \(zone.name) »")
                Spacer()
                TextField("", value: Binding(get: { zone.ledCount }, set: { c.setLEDs($0, of: zone.id) }), format: .number)
                    .multilineTextAlignment(.trailing).frame(width: 70)
                Stepper("", value: Binding(get: { zone.ledCount }, set: { c.setLEDs($0, of: zone.id) }), in: 1...4000).labelsHidden()
            }
            Toggle("Allumer la bande sélectionnée en rouge sur les LEDs", isOn: $identify)
        } header: {
            Text("Bandes sur ce câble DATA")
        } footer: {
            Text("Dans l'ordre du câble, en partant de l'alimentation, sens alterné (montage en S). Ajuste les LEDs jusqu'à ce que le rouge s'arrête pile au bout de la bande : la bande suivante prend ou rend la différence.")
                .font(.caption).foregroundStyle(.secondary)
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
                ForEach(Fader.allCases) { f in
                    HStack {
                        Text("Fader \(f.rawValue)")
                        Spacer()
                        Text(c.ccMap.first { $0.value == f }.map { "CC \($0.key)" } ?? "—").foregroundStyle(.secondary)
                        Button(c.faderLearn == f ? "Bouge un potard…" : "Apprendre") { c.faderLearn = f }
                    }
                }
            }
            SwiftUI.Section("Piloter depuis un téléphone ou une tablette") {
                Toggle("Ouvrir la page de contrôle au réseau local", isOn: $c.webRemote)
                Text(c.webRemote
                     ? "Sur le même Wi-Fi, ouvre http://\(ProcessInfo.processInfo.hostName):\(WebServer.port) dans le navigateur. Tout appareil du réseau peut alors piloter le show."
                     : "Coupé : la page n'est accessible que depuis ce Mac.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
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
