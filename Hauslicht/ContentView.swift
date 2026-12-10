import SwiftUI

@MainActor
struct ContentView: View {
    @ObservedObject var store: LightStore
    @State private var showsConnection = false
    @Environment(\.scenePhase) private var scenePhase

    private let accent = Color(red: 0.94, green: 0.68, blue: 0.36)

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

                    if store.lights.isEmpty {
                        emptyState
                    } else {
                        Text("Lampen")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)

                        LazyVStack(spacing: 12) {
                            ForEach(store.lights) { light in
                                LightCard(
                                    light: light,
                                    isPending: store.isLoading || store.pendingIDs.contains(light.id),
                                    setPower: { await store.setPower(light, on: $0) },
                                    setBrightness: { await store.setBrightness(light, percent: $0) }
                                )
                            }
                        }
                        .id(store.connectionURL)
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
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await store.reload() }
            }
        }
    }

    private var overview: some View {
        let switchedOn = store.lights.filter { $0.isAvailable && $0.isOn }.count

        return VStack(alignment: .leading, spacing: 13) {
            Label(
                store.mode == .demo ? "Demomodus" : "Home Assistant",
                systemImage: store.mode == .demo ? "sparkles" : "house"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(accent)

            Text("Zuhause")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)

            if store.lights.isEmpty && store.isLoading {
                ProgressView("Lampen werden geladen …")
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
                    Label("Home Assistant verbinden", systemImage: "arrow.right")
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

    @ViewBuilder private var emptyState: some View {
        if !store.isLoading {
            if store.errorMessage == nil {
                ContentUnavailableView(
                    "Keine Lampen gefunden",
                    systemImage: "lightbulb",
                    description: Text("Prüfe, ob deine Lampen in Home Assistant verfügbar sind.")
                )
            }
            Button {
                Task { await store.reload() }
            } label: {
                Label("Lampen neu laden", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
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
    @State private var address = ""
    @State private var token = ""
    @State private var isConnecting = false
    @State private var connectionError: String?

    var body: some View {
        NavigationStack {
            Form {
                if store.mode == .connected {
                    Section("Aktive Verbindung") {
                        if let url = store.connectionURL {
                            Text(url)
                        }
                        Button("Verbindung trennen", role: .destructive) {
                            store.disconnect()
                            dismiss()
                        }
                        .disabled(isConnecting)
                    }
                }

                Section {
                    TextField("http://homeassistant.local:8123", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Home-Assistant-Adresse")
                    SecureField("Langlebiges Zugriffstoken", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        connect()
                    } label: {
                        if isConnecting {
                            ProgressView("Verbindung wird geprüft …")
                        } else {
                            Text("Verbinden")
                        }
                    }
                    .disabled(isConnecting || store.isLoading || !store.pendingIDs.isEmpty
                              || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Home Assistant")
                } footer: {
                    Text("Erstelle das Zugriffstoken in deinem Home-Assistant-Profil unter „Sicherheit“.")
                }

                if let connectionError {
                    Section {
                        Label(connectionError, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
            }
            .navigationTitle("Verbindung")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                        .disabled(isConnecting)
                }
            }
            .interactiveDismissDisabled(isConnecting)
            .onAppear { address = store.connectionURL ?? "" }
        }
    }

    private func connect() {
        isConnecting = true
        connectionError = nil
        Task {
            let success = await store.connect(url: address, token: token)
            isConnecting = false
            if success {
                token = ""
                dismiss()
            } else {
                connectionError = store.errorMessage ?? "Home Assistant konnte nicht verbunden werden."
            }
        }
    }
}
