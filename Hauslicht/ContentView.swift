import SwiftUI

@MainActor
struct ContentView: View {
    @ObservedObject var store: LightStore
    @State private var showsConnection = false
    @State private var hueSection: HueSection = .lights
    @Environment(\.scenePhase) private var scenePhase

    private let accent = Color(red: 0.94, green: 0.68, blue: 0.36)

    private enum HueSection: String, CaseIterable, Hashable {
        case lights = "Lampen"
        case scenes = "Szenen"
        case devices = "Zubehör"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    overview

                    if let message = store.errorMessage {
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                            .accessibilityAddTraits(.updatesFrequently)
                    }

                    if store.mode == .hueBridge {
                        Picker("Hue-Bereich", selection: $hueSection) {
                            ForEach(HueSection.allCases, id: \.self) { section in
                                Text(section.rawValue).tag(section)
                            }
                        }
                        .pickerStyle(.segmented)

                        switch hueSection {
                        case .lights:
                            lightsSection
                        case .scenes:
                            scenesSection
                        case .devices:
                            devicesSection
                        }
                    } else {
                        lightsSection
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .refreshable { await store.reload() }
            .navigationTitle("Hauslicht")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsConnection = true
                    } label: {
                        Label("Verbindung", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Verbindung einstellen")
                }
            }
            .sheet(isPresented: $showsConnection) {
                ConnectionView(store: store)
            }
        }
        .task { await store.reload() }
        .onChange(of: store.connectionURL) { _, _ in hueSection = .lights }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await store.reload() }
            }
        }
    }

    private var connectionLabel: (title: String, icon: String) {
        switch store.mode {
        case .demo: ("Demomodus", "sparkles")
        case .connected: ("Home Assistant", "house")
        case .hueBridge: ("Philips Hue", "lightbulb.fill")
        }
    }

    private var overview: some View {
        let switchedOn = store.lights.filter { $0.isAvailable && $0.isOn }.count

        return VStack(alignment: .leading, spacing: 13) {
            Label(connectionLabel.title, systemImage: connectionLabel.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)

            Text("Zuhause")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)

            if store.lights.isEmpty && store.isLoading {
                ProgressView(store.mode == .hueBridge ? "Hue-Geräte werden geladen …" : "Lampen werden geladen …")
                    .tint(accent)
            } else if !store.lights.isEmpty {
                Text(switchedOn == 1 ? "1 Lampe eingeschaltet" : "\(switchedOn) Lampen eingeschaltet")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.82))
            }

            if store.mode == .demo {
                Button {
                    showsConnection = true
                } label: {
                    Label("Geräte verbinden", systemImage: "arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .foregroundStyle(.white)
        .background(
            LinearGradient(
                colors: [Color(red: 0.20, green: 0.15, blue: 0.12), Color(red: 0.09, green: 0.10, blue: 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    @ViewBuilder private var lightsSection: some View {
        if store.lights.isEmpty {
            if !store.isLoading {
                if store.errorMessage == nil {
                    let description = store.mode == .hueBridge
                        ? "Die Hue Bridge meldet keine Lampen."
                        : "Prüfe, ob deine Lampen in Home Assistant verfügbar sind."
                    ContentUnavailableView("Keine Lampen gefunden", systemImage: "lightbulb", description: Text(description))
                }
                Button {
                    Task { await store.reload() }
                } label: {
                    Label("Lampen neu laden", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        } else {
            if store.mode != .hueBridge {
                Text("Lampen")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
            }

            LazyVStack(spacing: 12) {
                ForEach(store.lights) { light in
                    LightCard(
                        light: light,
                        isPending: store.isLoading || store.pendingIDs.contains(light.id) || store.recallingSceneID != nil,
                        setPower: { await store.setPower(light, on: $0) },
                        setBrightness: { await store.setBrightness(light, percent: $0) }
                    )
                }
            }
            .id(store.connectionURL)
        }
    }

    @ViewBuilder private var scenesSection: some View {
        if store.scenes.isEmpty {
            if !store.isLoading && store.errorMessage == nil {
                ContentUnavailableView(
                    "Keine Szenen gefunden",
                    systemImage: "sparkles",
                    description: Text("Auf der Hue Bridge sind keine Szenen gespeichert.")
                )
            }
        } else {
            LazyVStack(spacing: 12) {
                ForEach(store.scenes) { scene in
                    Button {
                        Task { await store.recall(scene) }
                    } label: {
                        HStack(spacing: 12) {
                            HueItemLabel(name: scene.name, detail: scene.groupName, icon: "sparkles")
                            Spacer(minLength: 0)
                            if store.recallingSceneID == scene.id {
                                ProgressView()
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.brown)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19))
                        .contentShape(RoundedRectangle(cornerRadius: 19))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Aktiviert diese Szene auf der Hue Bridge.")
                    .disabled(store.isLoading || !store.pendingIDs.isEmpty || store.recallingSceneID != nil)
                }
            }
        }
    }

    @ViewBuilder private var devicesSection: some View {
        if store.devices.isEmpty {
            if !store.isLoading && store.errorMessage == nil {
                ContentUnavailableView("Kein Zubehör gefunden", systemImage: "dot.radiowaves.left.and.right")
            }
        } else {
            LazyVStack(spacing: 12) {
                ForEach(store.devices) { device in
                    let details = [device.kind, device.model].compactMap { $0 }.joined(separator: " · ")
                    HueItemLabel(name: device.name, detail: details.isEmpty ? nil : details, icon: "dot.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19))
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct HueItemLabel: View {
    let name: String
    let detail: String?
    let icon: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(Color.brown)
                .background(Color.brown.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
        }
    }
}

@MainActor
private struct LightCard: View {
    let light: Light
    let isPending: Bool
    let setPower: @MainActor (Bool) async -> Void
    let setBrightness: @MainActor (Int) async -> Void

    @State private var draftBrightness: Int?

    private var status: String {
        guard light.isAvailable else { return "Nicht erreichbar" }
        return light.isOn ? "Ein" : "Aus"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: light.isOn && light.isAvailable ? "lightbulb.fill" : "lightbulb")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(light.isOn && light.isAvailable ? Color.brown : Color.secondary)
                    .background(
                        light.isOn && light.isAvailable ? Color.yellow.opacity(0.23) : Color.secondary.opacity(0.11),
                        in: RoundedRectangle(cornerRadius: 13)
                    )
                    .accessibilityHidden(true)

                Toggle(isOn: Binding(get: { light.isOn }, set: { value in
                    Task { await setPower(value) }
                })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(light.name).font(.headline)
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.brown)
                .disabled(isPending || !light.isAvailable)
                .accessibilityValue(status)
            }

            if light.supportsDimming && light.isAvailable && light.isOn {
                let brightness = light.brightnessPercent ?? 100

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Helligkeit")
                        Spacer()
                        Text("\(draftBrightness ?? brightness) %")
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                    Slider(
                        value: Binding(
                            get: { Double(draftBrightness ?? brightness) },
                            set: { draftBrightness = Int($0) }
                        ),
                        in: 0...100,
                        step: 1
                    ) {
                        Text("Helligkeit von \(light.name)")
                    }
                    .tint(.brown)

                    if let draftBrightness, draftBrightness != brightness {
                        Button("Helligkeit übernehmen") {
                            Task {
                                await setBrightness(draftBrightness)
                                self.draftBrightness = nil
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(.brown)
                        .controlSize(.large)
                    }
                }
                .disabled(isPending)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19))
        .onChange(of: light.isOn) { _, _ in draftBrightness = nil }
        .onChange(of: light.isAvailable) { _, _ in draftBrightness = nil }
    }
}

@MainActor
private struct ConnectionView: View {
    @ObservedObject var store: LightStore
    @Environment(\.dismiss) private var dismiss
    @State private var hueAddress = ""
    @State private var homeAssistantAddress = ""
    @State private var token = ""
    @State private var connecting: Backend?
    @State private var isDiscoveringHue = false
    @State private var connectionError: (backend: Backend, message: String)?
    @FocusState private var focusedField: Field?

    private enum Backend: Equatable {
        case hueBridge
        case homeAssistant

        var fallbackError: String {
            switch self {
            case .hueBridge: "Die Hue Bridge konnte nicht verbunden werden."
            case .homeAssistant: "Home Assistant konnte nicht verbunden werden."
            }
        }
    }

    private enum Field: Hashable {
        case hueAddress
        case homeAssistantAddress
        case homeAssistantToken
    }

    private var isBusy: Bool {
        connecting != nil || isDiscoveringHue || store.isLoading
            || !store.pendingIDs.isEmpty || store.recallingSceneID != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if store.mode != .demo {
                    Section("Aktive Verbindung") {
                        if let url = store.connectionURL {
                            Text(url)
                        }
                        Button("Verbindung trennen", role: .destructive) {
                            store.disconnect()
                            dismiss()
                        }
                        .disabled(isBusy)
                    }
                }

                Section {
                    Button {
                        discoverHue()
                    } label: {
                        if isDiscoveringHue {
                            ProgressView("Hue Bridge wird gesucht …")
                        } else {
                            Label("Bridge suchen", systemImage: "magnifyingglass")
                        }
                    }
                    .disabled(isBusy)

                    TextField("IP-Adresse oder Hostname", text: $hueAddress)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .hueAddress)
                        .disabled(isDiscoveringHue || connecting != nil)
                        .accessibilityLabel("Adresse der Hue Bridge")

                    Button {
                        connect(.hueBridge)
                    } label: {
                        if connecting == .hueBridge {
                            ProgressView("Hue Bridge wird gekoppelt …")
                        } else {
                            Text("Bridge koppeln")
                        }
                    }
                    .disabled(isBusy || hueAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    connectionStatus(for: .hueBridge)
                } header: {
                    Text("Philips Hue Bridge")
                } footer: {
                    Text("Suche zuerst nach der Bridge und erlaube den Zugriff aufs lokale Netzwerk. Drücke danach die große Taste auf der Bridge und tippe innerhalb von 30 Sekunden auf „Bridge koppeln“.")
                }

                Section {
                    TextField("http://homeassistant.local:8123", text: $homeAssistantAddress)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .homeAssistantAddress)
                        .disabled(connecting != nil)
                        .accessibilityLabel("Home-Assistant-Adresse")
                    SecureField("Langlebiges Zugriffstoken", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .homeAssistantToken)
                        .disabled(connecting != nil)
                    Button {
                        connect(.homeAssistant)
                    } label: {
                        if connecting == .homeAssistant {
                            ProgressView("Verbindung wird geprüft …")
                        } else {
                            Text("Verbinden")
                        }
                    }
                    .disabled(isBusy || homeAssistantAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    connectionStatus(for: .homeAssistant)
                } header: {
                    Text("Home Assistant")
                } footer: {
                    Text("Erstelle das Zugriffstoken in deinem Home-Assistant-Profil unter „Sicherheit“.")
                }
            }
            .navigationTitle("Verbindung")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                        .disabled(connecting != nil || isDiscoveringHue)
                }
            }
            .interactiveDismissDisabled(connecting != nil || isDiscoveringHue)
            .onAppear {
                switch store.mode {
                case .hueBridge: hueAddress = store.connectionURL ?? ""
                case .connected: homeAssistantAddress = store.connectionURL ?? ""
                case .demo: break
                }
            }
        }
    }

    @ViewBuilder private func connectionStatus(for backend: Backend) -> some View {
        if let connectionError, connectionError.backend == backend {
            Label(connectionError.message, systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private func discoverHue() {
        focusedField = nil
        isDiscoveringHue = true
        connectionError = nil
        Task {
            if let address = await HueDiscovery.findBridge() {
                hueAddress = address
            } else {
                connectionError = (.hueBridge, "Keine Hue Bridge gefunden. Prüfe das WLAN und erlaube Hauslicht den Zugriff aufs lokale Netzwerk. Du kannst die Adresse auch manuell eingeben.")
            }
            isDiscoveringHue = false
        }
    }

    private func connect(_ backend: Backend) {
        focusedField = nil
        connecting = backend
        connectionError = nil
        Task {
            let success: Bool
            switch backend {
            case .hueBridge:
                success = await store.connectToHue(host: hueAddress)
            case .homeAssistant:
                success = await store.connect(url: homeAssistantAddress, token: token)
            }
            connecting = nil
            if success {
                token = ""
                dismiss()
            } else {
                connectionError = (backend, store.errorMessage ?? backend.fallbackError)
            }
        }
    }
}
