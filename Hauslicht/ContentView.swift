import SwiftUI
import UIKit

@MainActor
struct ContentView: View {
    @ObservedObject var store: LightStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: MainTab = .lights
    @State private var selectedRoom: String?
    @State private var expandedLightID: Light.ID?
    @State private var showsConnection = false
    @State private var transferResult: String?
    @AppStorage("favorite-scene-ids") private var favoriteSceneData = Data()

    private enum MainTab: Hashable {
        case lights
        case scenes
    }

    private var roomNames: RoomNames { RoomNames(store: store) }
    private var rooms: [String] { roomNames.labels }

    private var visibleLights: [Light] {
        guard let selectedRoom else { return store.lights }
        let names = roomNames
        return store.lights.filter { $0.roomName.map(names.label(for:)) == selectedRoom }
    }

    private var visibleScenes: [HauslichtScene] {
        let scenes = HauslichtScene.all(in: store)
        guard let selectedRoom else { return scenes }
        let names = roomNames
        return scenes.filter { names.matches($0.rooms, selection: selectedRoom) }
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
        case .connected: "Home Assistant"
        case .hueBridge: "Philips Hue"
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                overview
                    .navigationTitle(selectedRoom ?? "Hauslicht")
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button {
                                Task { transferResult = await store.writeSceneTransfer() }
                            } label: {
                                Label("Szenenumzug vorbereiten", systemImage: "square.and.arrow.up")
                            }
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
        .alert("Szenenumzug", isPresented: Binding(
            get: { transferResult != nil },
            set: { if !$0 { transferResult = nil } }
        )) {
            Button("OK") { transferResult = nil }
        } message: { Text(transferResult ?? "") }
        .task { await store.reload() }
        .onChange(of: store.connectionURL) { _, _ in
            selectedRoom = nil
            expandedLightID = nil
        }
        .onChange(of: selectedRoom) { _, _ in expandedLightID = nil }
        .onChange(of: rooms) { _, names in
            if let selectedRoom, !names.contains(selectedRoom) {
                let equivalent = roomNames.label(for: selectedRoom)
                self.selectedRoom = names.contains(equivalent) ? equivalent : nil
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
                        Label("Geräte verbinden", systemImage: "link")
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

private struct RoomNames {
    private static let commonAliases = [
        (german: ["flur"], english: ["hallway", "corridor"]),
        (german: ["küche", "kueche"], english: ["kitchen"]),
        (german: ["wohnzimmer"], english: ["living room"]),
        (german: ["esszimmer"], english: ["dining room"]),
        (german: ["schlafzimmer"], english: ["bedroom"]),
        (german: ["bad", "badezimmer"], english: ["bathroom"]),
        (german: ["arbeitszimmer", "büro", "buero"], english: ["office", "home office"]),
        (german: ["gästezimmer", "gaestezimmer"], english: ["guest room"]),
    ]

    private let aliases: [String: String]
    let labels: [String]

    @MainActor init(store: LightStore) {
        let lightRooms = Set(store.lights.compactMap(\.roomName) + store.scenes.compactMap(\.groupName))
        let appleRooms = Set(store.homeScenes.flatMap(\.roomNames))
        var matches: [String: String] = [:]

        // HomeKit publishes a home name when there are multiple homes. There is no
        // reliable mapping from one local Hue Bridge to those distinct HomeKit rooms.
        if !store.homeScenes.contains(where: { $0.homeName != nil }) {
            for pair in Self.commonAliases {
                let comparable = Set(pair.german + pair.english)
                let bridge = lightRooms.filter { comparable.contains(Self.normalized($0)) }
                let apple = appleRooms.filter { comparable.contains(Self.normalized($0)) }
                guard bridge.count == 1, apple.count == 1,
                      let directName = bridge.first, let appleName = apple.first else { continue }
                let directIsGerman = pair.german.contains(Self.normalized(directName))
                let appleIsGerman = pair.german.contains(Self.normalized(appleName))
                guard directIsGerman != appleIsGerman else { continue }
                let label = directIsGerman ? directName : appleName
                matches[directName] = label
                matches[appleName] = label
            }
        }

        aliases = matches
        labels = Set(lightRooms.union(appleRooms).map { matches[$0] ?? $0 })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func label(for original: String) -> String { aliases[original] ?? original }

    func matches(_ originals: [String], selection: String) -> Bool {
        originals.contains { label(for: $0) == selection }
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

private enum HauslichtScene: Identifiable {
    enum Provider: String, CaseIterable, Hashable {
        case appleHome = "Apple Home"
        case hue = "Philips Hue"
    }

    case appleHome(AppleHomeScene)
    case hue(HueScene)

    var provider: Provider {
        switch self {
        case .appleHome: .appleHome
        case .hue: .hue
        }
    }

    var id: String { "\(provider.rawValue)-\(actionID)" }

    var actionID: String {
        switch self {
        case .appleHome(let scene): scene.id
        case .hue(let scene): scene.id
        }
    }

    var name: String {
        switch self {
        case .appleHome(let scene): scene.name
        case .hue(let scene): scene.name
        }
    }

    var rooms: [String] {
        switch self {
        case .appleHome(let scene): scene.roomNames
        case .hue(let scene): scene.groupName.map { [$0] } ?? []
        }
    }

    var detail: String {
        let group: String?
        switch self {
        case .appleHome(let scene):
            let roomLabel = scene.groupName ?? (scene.roomNames.count > 1 ? "\(scene.roomNames.count) Räume" : nil)
            group = [scene.homeName, roomLabel].compactMap { $0 }.joined(separator: " · ")
        case .hue(let scene):
            group = scene.groupName
        }
        return [provider.rawValue, group].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var quickDetail: String {
        guard provider == .appleHome else { return "Hue" }
        let count = rooms.count
        if count == 0 { return "Apple Home" }
        return count == 1 ? "Apple Home · 1 Raum" : "Apple Home · \(count) Räume"
    }

    @MainActor static func all(in store: LightStore) -> [Self] {
        store.homeScenes.map(Self.appleHome) + store.scenes.map(Self.hue)
    }

    @MainActor func recall(using store: LightStore) async {
        switch self {
        case .appleHome(let scene): await store.recall(scene)
        case .hue(let scene): await store.recall(scene)
        }
    }
}

@MainActor
private struct AppleHomeConnectionControl: View {
    @ObservedObject var store: LightStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch store.appleHomeAccess {
        case .notRequested:
            Button {
                store.connectAppleHome()
            } label: {
                Label("Apple Home verbinden", systemImage: "house")
                    .frame(minHeight: 34)
            }
        case .loading:
            ProgressView("Lade Apple-Home-Szenen …")
        case .authorized:
            let count = store.homeScenes.count
            Label(count == 1 ? "1 Szene verfügbar" : "\(count) Szenen verfügbar", systemImage: "checkmark.circle")
        case .denied:
            VStack(alignment: .leading, spacing: 6) {
                Text("Erlaube Hauslicht in den iPhone-Einstellungen den Zugriff auf Apple Home.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Einstellungen öffnen") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
            }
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
                        Text(scene.quickDetail)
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
            .disabled(store.isLoading || !store.pendingIDs.isEmpty || store.recallingSceneID != nil)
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
    @State private var provider: HauslichtScene.Provider?

    init(store: LightStore, favoriteSceneIDs: Binding<[HauslichtScene.ID]>,
         showConnections: @escaping () -> Void) {
        self.store = store
        _provider = State(initialValue: store.appleHomeAccess == .authorized && !store.homeScenes.isEmpty ? .appleHome : nil)
        _favoriteSceneIDs = favoriteSceneIDs
        self.showConnections = showConnections
    }

    private var scenes: [HauslichtScene] { HauslichtScene.all(in: store) }

    private var providers: [HauslichtScene.Provider] {
        HauslichtScene.Provider.allCases.filter { provider in
            scenes.contains { $0.provider == provider }
        }
    }

    private var roomNames: RoomNames { RoomNames(store: store) }

    private var groups: [String] {
        let names = roomNames
        return Set(scenes.flatMap(\.rooms).map(names.label(for:)))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var displayedScenes: [HauslichtScene] {
        let names = roomNames
        return scenes.filter { scene in
            (room.map { names.matches(scene.rooms, selection: $0) } ?? true) &&
                (provider == nil || scene.provider == provider) &&
                (search.isEmpty || scene.name.localizedStandardContains(search)
                    || scene.rooms.contains {
                        $0.localizedStandardContains(search) || names.label(for: $0).localizedStandardContains(search)
                    })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if store.appleHomeAccess != .authorized {
                    Section {
                        AppleHomeConnectionControl(store: store)
                    }
                }
                if let message = store.errorMessage {
                    ErrorRow(message: message)
                }
                if displayedScenes.isEmpty && store.appleHomeAccess != .loading && !store.isLoading {
                    ContentUnavailableView("Keine Szenen gefunden", systemImage: "sparkles")
                }
                ForEach(displayedScenes) { scene in
                    SceneRow(store: store, scene: scene, favoriteSceneIDs: $favoriteSceneIDs)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Szenen")
            .searchable(text: $search, prompt: "Szenen suchen")
            .refreshable { await store.reload() }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if providers.count > 1 || !groups.isEmpty {
                        Menu {
                            if providers.count > 1 {
                                Picker("Quelle", selection: $provider) {
                                    Text("Alle Quellen").tag(nil as HauslichtScene.Provider?)
                                    ForEach(providers, id: \.self) { item in
                                        Text(item.rawValue).tag(Optional(item))
                                    }
                                }
                            }
                            if !groups.isEmpty {
                                roomPicker(groups, selection: $room)
                            }
                        } label: {
                            Label("Szenen filtern", systemImage: "line.3.horizontal.decrease")
                                .labelStyle(.iconOnly)
                        }
                        .accessibilityValue([provider?.rawValue, room].compactMap { $0 }.joined(separator: ", "))
                    }
                    Button(action: showConnections) {
                        Label("Verbindung einstellen", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .onChange(of: groups, initial: true) { _, names in
                if let room, !names.contains(room) {
                    let equivalent = roomNames.label(for: room)
                    self.room = names.contains(equivalent) ? equivalent : nil
                }
            }
            .onChange(of: providers, initial: true) { old, choices in
                if let provider, !choices.contains(provider) {
                    self.provider = nil
                }
                if provider == nil, !old.contains(.appleHome), choices.contains(.appleHome) {
                    provider = .appleHome
                }
            }
        }
    }
}

@MainActor
private struct SceneDetailView: View {
    @ObservedObject var store: LightStore
    let scene: HauslichtScene
    @Binding var favoriteSceneIDs: [HauslichtScene.ID]

    private var isFavorite: Bool { favoriteSceneIDs.contains(scene.id) }

    var body: some View {
        List {
            Section {
                LabeledContent("Quelle", value: scene.provider.rawValue)
                if !scene.rooms.isEmpty {
                    LabeledContent("Räume", value: scene.rooms.joined(separator: ", "))
                }
                if case let .appleHome(homeScene) = scene, let homeName = homeScene.homeName {
                    LabeledContent("Zuhause", value: homeName)
                }
                if let message = store.errorMessage {
                    ErrorRow(message: message)
                }
            }
            if case let .appleHome(homeScene) = scene {
                deviceSettings(for: homeScene)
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
                .disabled(store.isLoading || !store.pendingIDs.isEmpty || store.recallingSceneID != nil)
            }
        }
    }

    @ViewBuilder private func deviceSettings(for homeScene: AppleHomeScene) -> some View {
        let groups = Dictionary(grouping: homeScene.settings, by: \.roomName)
        let rooms = groups.keys.sorted {
            switch ($0, $1) {
            case let (left?, right?): left.localizedStandardCompare(right) == .orderedAscending
            case (_?, nil): true
            default: false
            }
        }

        ForEach(rooms, id: \.self) { room in
            Section(room ?? "Geräteeinstellungen") {
                accessoryRows(for: groups[room] ?? [])
            }
        }
        if homeScene.actionCount == 0 {
            Text("Die Szene enthält keine Geräteaktionen.")
                .foregroundStyle(.secondary)
        } else if homeScene.actionCount > homeScene.settings.count {
            Text("Weitere Aktionen führt Apple Home beim Aktivieren der Szene aus.")
                .foregroundStyle(.secondary)
        }
    }

    private func accessoryRows(for settings: [AppleHomeSceneSetting]) -> some View {
        let accessories = Dictionary(grouping: settings, by: \.accessoryID)
        let ids = accessories.keys.sorted { left, right in
            let firstName = accessories[left]?.first?.accessoryName ?? ""
            let secondName = accessories[right]?.first?.accessoryName ?? ""
            let comparison = firstName.localizedStandardCompare(secondName)
            return comparison == .orderedSame ? left < right : comparison == .orderedAscending
        }

        return ForEach(ids, id: \.self) { id in
            if let values = accessories[id], let first = values.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text(first.accessoryName)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(values) { setting in
                        LabeledContent(setting.title, value: setting.value)
                            .font(.subheadline)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .contain)
            }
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
                    AppleHomeConnectionControl(store: store)
                } header: {
                    Text("Apple Home")
                } footer: {
                    Text("Aktiviere deine vorhandenen Apple-Home-Szenen und sieh ihre Geräteeinstellungen ein.")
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
