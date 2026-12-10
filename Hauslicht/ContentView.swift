import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ContentView: View {
    @ObservedObject var store: LightStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: MainTab = .lights
    @State private var selectedRoom: String?
    @State private var expandedLightID: Light.ID?
    @State private var showsConnection = false
    @AppStorage("favorite-scene-ids") private var favoriteSceneData = Data()

    private enum MainTab: Hashable {
        case lights
        case scenes
    }

    private var rooms: [String] {
        Set(store.lights.compactMap(\.roomName))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var visibleLights: [Light] {
        guard let selectedRoom else { return store.lights }
        return store.lights.filter { $0.roomName == selectedRoom }
    }

    private var visibleScenes: [HauslichtScene] {
        let scenes = HauslichtScene.all(in: store)
        guard let selectedRoom else { return scenes }
        return scenes.filter { $0.rooms(using: store.lights).contains(selectedRoom) }
    }

    private var favoriteSceneIDs: [HauslichtScene.ID] {
        (try? JSONDecoder().decode([HauslichtScene.ID].self, from: favoriteSceneData)) ?? []
    }

    private var favoriteBinding: Binding<[HauslichtScene.ID]> {
        Binding {
            favoriteSceneIDs
        } set: { ids in
            if let data = try? JSONEncoder().encode(ids) {
                favoriteSceneData = data
            }
        }
    }

    private var connectionName: String {
        switch store.mode {
        case .demo: "Demomodus"
        case .hueBridge: "Hue Bridge"
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                overview
                    .navigationTitle(selectedRoom ?? "ray")
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            if !rooms.isEmpty {
                                Menu {
                                    roomPicker(rooms, selection: $selectedRoom)
                                } label: {
                                    Label("Raum auswählen", systemImage: "square.grid.2x2")
                                        .labelStyle(.iconOnly)
                                }
                                .accessibilityValue(selectedRoom ?? "Alle Räume")
                            }
                            Button {
                                showsConnection = true
                            } label: {
                                Label("Verbindung einstellen", systemImage: "gearshape")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
            }
            .tabItem {
                Label("Licht", systemImage: "lightbulb")
            }
            .tag(MainTab.lights)

            SceneCatalogView(store: store, favoriteSceneIDs: favoriteBinding) {
                showsConnection = true
            }
            .tabItem {
                Label("Szenen", systemImage: "sparkles")
            }
            .tag(MainTab.scenes)
        }
        .sheet(isPresented: $showsConnection) {
            ConnectionView(store: store)
        }
        .task {
            if scenePhase == .active { await store.reload() }
        }
        .onChange(of: store.connectionURL) { _, _ in
            selectedRoom = nil
            expandedLightID = nil
        }
        .onChange(of: selectedRoom) { _, _ in expandedLightID = nil }
        .onChange(of: rooms) { _, names in
            if let selectedRoom, !names.contains(selectedRoom) {
                self.selectedRoom = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await store.reload() }
            }
        }
    }

    private var overview: some View {
        let lights = visibleLights
        let switchedOn = lights.filter { $0.isAvailable && $0.isOn }.count

        return List {
            Section {
                if store.isLoading && lights.isEmpty {
                    ProgressView("Lade Geräte …")
                } else {
                    LabeledContent(connectionName, value: switchedOn == 1 ? "1 Lampe an" : "\(switchedOn) Lampen an")
                }
                if store.mode == .demo {
                    Button {
                        showsConnection = true
                    } label: {
                        Label("Hue Bridge verbinden", systemImage: "link")
                    }
                }
                if let message = store.errorMessage {
                    ErrorRow(message: message)
                }
            }

            quickScenes

            Section("Lampen") {
                if lights.isEmpty && !store.isLoading {
                    ContentUnavailableView(
                        selectedRoom == nil ? "Keine Lampen gefunden" : "Keine Lampen in diesem Raum",
                        systemImage: "lightbulb"
                    )
                }
                ForEach(lights) { light in
                    LightRow(
                        light: light,
                        roomName: selectedRoom == nil ? light.roomName : nil,
                        isPending: store.isLoading || store.pendingIDs.contains(light.id) || store.recallingSceneID != nil,
                        isExpanded: expandedLightID == light.id,
                        toggleDetails: { expandedLightID = expandedLightID == light.id ? nil : light.id },
                        setPower: { await store.setPower(light, on: $0) },
                        setBrightness: { await store.setBrightness(light, percent: $0) }
                    )
                    .id(store.connectionURL.map { "\($0):\(light.id)" } ?? light.id)
                }
            }

            if !store.devices.isEmpty {
                Section {
                    NavigationLink {
                        AccessoriesView(store: store)
                    } label: {
                        LabeledContent {
                            Text(store.devices.count, format: .number)
                        } label: {
                            Label("Zubehör", systemImage: "dot.radiowaves.left.and.right")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await store.reload() }
    }

    @ViewBuilder private var quickScenes: some View {
        let visible = visibleScenes
        let favorites = favoriteSceneIDs
        let ids = Set(favorites)
        let scenesByID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = favorites.compactMap { scenesByID[$0] }
        let remaining = visible.lazy.filter { !ids.contains($0.id) }.prefix(max(0, 3 - pinned.count))
        let quick = pinned + Array(remaining)

        if !quick.isEmpty {
            Section("Schnellzugriff") {
                ForEach(quick) { scene in
                    SceneRow(store: store, scene: scene, favoriteSceneIDs: favoriteBinding)
                }
                Button {
                    tab = .scenes
                } label: {
                    Label("Alle Szenen", systemImage: "list.bullet")
                }
            }
        }
    }
}

@MainActor
private func roomPicker(_ rooms: [String], selection: Binding<String?>) -> some View {
    Picker("Raum", selection: selection) {
        Text("Alle Räume").tag(nil as String?)
        ForEach(rooms, id: \.self) { room in
            Text(room).tag(Optional(room))
        }
    }
}

private struct ErrorRow: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private enum HauslichtScene: Identifiable {
    case own(OwnScene)
    case bridge(HueScene)

    var id: String {
        switch self {
        case .own: "local-\(actionID)"
        case .bridge: "Philips Hue-\(actionID)"
        }
    }

    var actionID: String {
        switch self {
        case .own(let scene): scene.id.uuidString
        case .bridge(let scene): scene.id
        }
    }

    var name: String {
        switch self {
        case .own(let scene): scene.name
        case .bridge(let scene): scene.name
        }
    }

    var detail: String {
        switch self {
        case .own(let scene):
            scene.targets.count == 1 ? "1 Lampe" : "\(scene.targets.count) Lampen"
        case .bridge(let scene):
            scene.groupName ?? "Hue Bridge"
        }
    }

    func rooms(using lights: [Light]) -> [String] {
        switch self {
        case .own(let scene):
            let targetIDs = Set(scene.targets.map(\.lightID))
            return Set(lights.filter { targetIDs.contains($0.id) }.compactMap(\.roomName))
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        case .bridge(let scene):
            return scene.groupName.map { [$0] } ?? []
        }
    }

    @MainActor static func all(in store: LightStore) -> [Self] {
        store.ownScenes.map(Self.own) + store.scenes.map(Self.bridge)
    }

    @MainActor func recall(using store: LightStore) async {
        switch self {
        case .own(let scene): await store.recall(scene)
        case .bridge(let scene): await store.recall(scene)
        }
    }
}

@MainActor
private struct SceneRow: View {
    @ObservedObject var store: LightStore
    let scene: HauslichtScene
    @Binding var favoriteSceneIDs: [HauslichtScene.ID]

    var body: some View {
        HStack {
            NavigationLink {
                SceneDetailView(store: store, scene: scene, favoriteSceneIDs: $favoriteSceneIDs)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(scene.name)
                        Text(scene.detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    let isFavorite = favoriteSceneIDs.contains(scene.id)
                    Image(systemName: isFavorite ? "star.fill" : "sparkles")
                        .accessibilityLabel(isFavorite ? "Favorit" : "")
                }
            }
            Button {
                Task { await scene.recall(using: store) }
            } label: {
                if store.recallingSceneID == scene.actionID {
                    ProgressView()
                } else {
                    Label("Szene \(scene.name) aktivieren", systemImage: "play.circle")
                        .labelStyle(.iconOnly)
                        .font(.title2)
                }
            }
            .buttonStyle(.borderless)
            .disabled(store.mode != .hueBridge || store.isLoading || !store.pendingIDs.isEmpty || store.recallingSceneID != nil)
        }
    }
}

@MainActor
private struct SceneCatalogView: View {
    @ObservedObject var store: LightStore
    @Binding var favoriteSceneIDs: [HauslichtScene.ID]
    let showConnections: () -> Void
    @State private var search = ""
    @State private var room: String?
    @State private var editor: Editor?
    @State private var showsFileImporter = false
    @State private var importError: String?

    private enum Editor: String, Identifiable {
        case create, paste
        var id: Self { self }
    }

    private var scenes: [HauslichtScene] { HauslichtScene.all(in: store) }

    private var groups: [String] {
        Set(scenes.flatMap { $0.rooms(using: store.lights) })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func matchesFilters(_ scene: HauslichtScene) -> Bool {
        let rooms = scene.rooms(using: store.lights)
        return (room.map(rooms.contains) ?? true) &&
            (search.isEmpty || scene.name.localizedStandardContains(search)
                || rooms.contains { $0.localizedStandardContains(search) })
    }

    var body: some View {
        NavigationStack {
            List {
                if store.mode == .demo {
                    Button(action: showConnections) {
                        Label("Hue Bridge verbinden", systemImage: "link")
                    }
                }
                if let message = store.errorMessage {
                    ErrorRow(message: message)
                }
                sceneSections
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Szenen")
            .searchable(text: $search, prompt: "Szenen suchen")
            .refreshable { await store.reload() }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !groups.isEmpty {
                        Menu {
                            roomPicker(groups, selection: $room)
                        } label: {
                            Label("Raum auswählen", systemImage: "line.3.horizontal.decrease")
                                .labelStyle(.iconOnly)
                        }
                        .accessibilityValue(room ?? "Alle Räume")
                    }
                    Menu {
                        Button {
                            editor = .create
                        } label: {
                            Label("Szene aus Lampenzuständen", systemImage: "lightbulb")
                        }
                        .disabled(store.mode != .hueBridge || !store.lights.contains(where: \.isAvailable))

                        Button {
                            showsFileImporter = true
                        } label: {
                            Label("JSON-Datei importieren", systemImage: "folder")
                        }

                        Button {
                            editor = .paste
                        } label: {
                            Label("JSON einfügen", systemImage: "clipboard")
                        }
                    } label: {
                        Label("Szene hinzufügen", systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .onChange(of: groups) { _, names in
                if let room, !names.contains(room) {
                    self.room = nil
                }
            }
            .sheet(item: $editor) { editor in
                switch editor {
                case .create: SceneCaptureView(store: store, onSave: clearFilters)
                case .paste: ScenePasteView(store: store, onImport: clearFilters)
                }
            }
            .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.json]) { result in
                importFile(result)
            }
            .alert("Import fehlgeschlagen", isPresented: Binding {
                importError != nil
            } set: { showing in
                if !showing { importError = nil }
            }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
        }
    }

    @ViewBuilder private var sceneSections: some View {
        let own = store.ownScenes.map(HauslichtScene.own).filter(matchesFilters)
        let bridge = store.scenes.map(HauslichtScene.bridge).filter(matchesFilters)
        if !own.isEmpty {
            Section("Meine Szenen") {
                ForEach(own) { scene in
                    SceneRow(store: store, scene: scene, favoriteSceneIDs: $favoriteSceneIDs)
                }
            }
        }
        if !bridge.isEmpty {
            Section("Szenen der Hue Bridge") {
                ForEach(bridge) { scene in
                    SceneRow(store: store, scene: scene, favoriteSceneIDs: $favoriteSceneIDs)
                }
            }
        }
        if own.isEmpty && bridge.isEmpty && !store.isLoading {
            ContentUnavailableView("Keine Szenen gefunden", systemImage: "sparkles")
        }
    }

    private func importFile(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            try store.importOwnScenes(Data(contentsOf: url))
            clearFilters()
        } catch {
            importError = error.localizedDescription
        }
    }

    private func clearFilters() {
        search = ""
        room = nil
    }
}

@MainActor
private struct SceneCaptureView: View {
    @ObservedObject var store: LightStore
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selection: Set<Light.ID> = []
    @State private var isSaving = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Szenenname", text: $name)
                    .textInputAutocapitalization(.words)
                Section("Lampen auswählen") {
                    ForEach(store.lights.filter(\.isAvailable)) { light in
                        Toggle(isOn: selected(light.id)) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(light.name)
                                if let room = light.roomName {
                                    Text(room).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if let failure {
                    ErrorRow(message: failure)
                }
                if isSaving {
                    ProgressView("Lampen werden gelesen …")
                }
            }
            .navigationTitle("Neue Szene")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern", action: save)
                        .disabled(isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selection.isEmpty)
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func selected(_ id: Light.ID) -> Binding<Bool> {
        Binding {
            selection.contains(id)
        } set: { isSelected in
            if isSelected { selection.insert(id) } else { selection.remove(id) }
        }
    }

    private func save() {
        isSaving = true
        failure = nil
        Task {
            defer { isSaving = false }
            do {
                try await store.captureScene(name: name, lightIDs: selection)
                onSave()
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct ScenePasteView: View {
    @ObservedObject var store: LightStore
    let onImport: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var json = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Szenen-JSON") {
                    PasteButton(payloadType: String.self) { payloads in
                        if let first = payloads.first { json = first }
                    }
                    TextEditor(text: $json)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 180)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Szenen-JSON")
                }
                if let failure {
                    ErrorRow(message: failure)
                }
            }
            .navigationTitle("JSON einfügen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Importieren", action: importJSON)
                        .disabled(json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func importJSON() {
        do {
            try store.importOwnScenes(Data(json.utf8))
            onImport()
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

@MainActor
private struct SceneDetailView: View {
    @ObservedObject var store: LightStore
    let scene: HauslichtScene
    @Binding var favoriteSceneIDs: [HauslichtScene.ID]
    @Environment(\.dismiss) private var dismiss
    @State private var showsDeleteConfirmation = false
    @State private var deleteError: String?

    private var isFavorite: Bool { favoriteSceneIDs.contains(scene.id) }

    var body: some View {
        List {
            if let message = store.errorMessage {
                ErrorRow(message: message)
            }
            if let deleteError {
                ErrorRow(message: deleteError)
            }
            switch scene {
            case .own(let ownScene):
                targetSections(for: ownScene)
                Section {
                    Button("Szene löschen", role: .destructive) {
                        showsDeleteConfirmation = true
                    }
                    .disabled(store.recallingSceneID != nil)
                }
            case .bridge(let bridgeScene):
                LabeledContent("Quelle", value: "Hue Bridge")
                if let group = bridgeScene.groupName {
                    LabeledContent("Raum oder Zone", value: group)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(scene.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if isFavorite {
                        favoriteSceneIDs.removeAll { $0 == scene.id }
                    } else {
                        favoriteSceneIDs.insert(scene.id, at: 0)
                    }
                } label: {
                    Label(
                        isFavorite ? "Aus Favoriten entfernen" : "Als Favorit markieren",
                        systemImage: isFavorite ? "star.fill" : "star"
                    )
                    .labelStyle(.iconOnly)
                }
                Button {
                    Task { await scene.recall(using: store) }
                } label: {
                    if store.recallingSceneID == scene.actionID {
                        ProgressView()
                    } else {
                        Label("Szene aktivieren", systemImage: "play.fill")
                            .labelStyle(.iconOnly)
                    }
                }
                .disabled(store.mode != .hueBridge || store.isLoading || !store.pendingIDs.isEmpty || store.recallingSceneID != nil)
            }
        }
        .confirmationDialog("Szene löschen?", isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
            Button("Löschen", role: .destructive, action: delete)
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(scene.name)
        }
    }

    private func targetSections(for scene: OwnScene) -> some View {
        ForEach(scene.targets, id: \.lightID) { target in
            let light = store.lights.first { $0.id == target.lightID }
            Section(light?.name ?? "Lampe") {
                if let room = light?.roomName {
                    LabeledContent("Raum", value: room)
                }
                if let on = target.on {
                    LabeledContent("Schaltzustand", value: on ? "Ein" : "Aus")
                }
                if let brightness = target.brightness {
                    LabeledContent("Helligkeit", value: "\(brightness.formatted()) %")
                }
                if let temperature = target.colorTemperature {
                    LabeledContent("Farbtemperatur", value: "\(temperature) Mired")
                }
                if let color = target.xy {
                    LabeledContent("Farbe (CIE xy)", value: "\(color.x), \(color.y)")
                }
                if light == nil {
                    Text("Diese Lampe ist zurzeit nicht verfügbar.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func delete() {
        guard case let .own(ownScene) = scene else { return }
        do {
            try store.deleteOwnScene(ownScene)
            favoriteSceneIDs.removeAll { $0 == scene.id }
            dismiss()
        } catch {
            deleteError = error.localizedDescription
        }
    }
}

@MainActor
private struct AccessoriesView: View {
    @ObservedObject var store: LightStore

    var body: some View {
        List(store.devices) { device in
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                    let details = [device.kind, device.model].compactMap { $0 }.joined(separator: " · ")
                    if !details.isEmpty {
                        Text(details)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "dot.radiowaves.left.and.right")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Zubehör")
    }
}

@MainActor
private struct LightRow: View {
    let light: Light
    let roomName: String?
    let isPending: Bool
    let isExpanded: Bool
    let toggleDetails: () -> Void
    let setPower: @MainActor (Bool) async -> Void
    let setBrightness: @MainActor (Int) async -> Void

    @State private var draftBrightness: Int?

    private var canDim: Bool {
        light.supportsDimming && light.isAvailable && light.isOn
    }

    private var status: String {
        if !light.isAvailable { return "Nicht erreichbar" }
        if !light.isOn { return "Aus" }
        if let brightness = light.brightnessPercent, light.supportsDimming { return "\(brightness) %" }
        return "Ein"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                if canDim {
                    Button(action: toggleDetails) {
                        HStack(spacing: 8) {
                            lightLabel
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint(isExpanded ? "Blendet die Dimmersteuerung aus." : "Zeigt die Dimmersteuerung.")
                } else {
                    lightLabel
                        .accessibilityElement(children: .combine)
                }

                Toggle(isOn: Binding(get: { light.isOn }, set: { value in
                    Task { await setPower(value) }
                })) {
                    Text(light.name)
                }
                .labelsHidden()
                .disabled(isPending || !light.isAvailable)
            }

            if canDim && isExpanded {
                brightnessControl
            }
        }
        .onChange(of: light.isOn) { _, _ in draftBrightness = nil }
        .onChange(of: light.isAvailable) { _, _ in draftBrightness = nil }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded { draftBrightness = nil }
        }
    }

    private var lightLabel: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(light.name)
                    .foregroundStyle(.primary)
                Text([roomName, status].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
        } icon: {
            Image(systemName: light.isOn && light.isAvailable ? "lightbulb.fill" : "lightbulb")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private var brightnessControl: some View {
        let brightness = light.brightnessPercent ?? 100
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Helligkeit")
                Spacer()
                Text("\(draftBrightness ?? brightness) %").monospacedDigit()
            }
            .font(.caption)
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

            if let draftBrightness, draftBrightness != brightness {
                Button("Helligkeit übernehmen") {
                    Task {
                        await setBrightness(draftBrightness)
                        self.draftBrightness = nil
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .disabled(isPending)
    }
}

@MainActor
private struct ConnectionView: View {
    @ObservedObject var store: LightStore
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var isConnecting = false
    @State private var isDiscovering = false
    @State private var connectionError: String?
    @FocusState private var isAddressFocused: Bool

    private var isBusy: Bool {
        isConnecting || isDiscovering || store.isLoading
            || !store.pendingIDs.isEmpty || store.recallingSceneID != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if store.mode == .hueBridge {
                    Section("Aktive Verbindung") {
                        if let url = store.connectionURL {
                            LabeledContent("Adresse", value: url)
                        }
                        Button("Verbindung trennen", role: .destructive) {
                            store.disconnect()
                            dismiss()
                        }
                        .disabled(isBusy)
                    }
                }

                Section {
                    Button(action: discover) {
                        if isDiscovering {
                            ProgressView("Hue Bridge wird gesucht …")
                        } else {
                            Label("Bridge suchen", systemImage: "magnifyingglass")
                        }
                    }
                    .disabled(isBusy)

                    TextField("IP-Adresse oder Hostname", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isAddressFocused)
                        .disabled(isDiscovering || isConnecting)
                        .accessibilityLabel("Adresse der Hue Bridge")

                    Button(action: connect) {
                        if isConnecting {
                            ProgressView("Hue Bridge wird gekoppelt …")
                        } else {
                            Text("Bridge koppeln")
                        }
                    }
                    .disabled(isBusy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let connectionError {
                        ErrorRow(message: connectionError)
                    }
                } header: {
                    Text("Philips Hue Bridge")
                } footer: {
                    Text("Suche die Bridge und erlaube den Zugriff aufs lokale Netzwerk. Drücke danach die große Taste auf der Bridge und tippe innerhalb von 30 Sekunden auf „Bridge koppeln“.")
                }
            }
            .navigationTitle("Verbindung")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                        .disabled(isConnecting || isDiscovering)
                }
            }
            .interactiveDismissDisabled(isConnecting || isDiscovering)
            .onAppear { address = store.connectionURL ?? "" }
        }
    }

    private func discover() {
        isAddressFocused = false
        isDiscovering = true
        connectionError = nil
        Task {
            defer { isDiscovering = false }
            if let discoveredAddress = await HueDiscovery.findBridge() {
                address = discoveredAddress
            } else {
                connectionError = "Keine Hue Bridge gefunden. Prüfe das WLAN und erlaube ray den Zugriff aufs lokale Netzwerk. Du kannst die Adresse auch manuell eingeben."
            }
        }
    }

    private func connect() {
        isAddressFocused = false
        isConnecting = true
        connectionError = nil
        Task {
            defer { isConnecting = false }
            if await store.connectToHue(host: address) {
                dismiss()
            } else {
                connectionError = store.errorMessage ?? "Die Hue Bridge konnte nicht verbunden werden."
            }
        }
    }
}
