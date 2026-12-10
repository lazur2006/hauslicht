import SwiftUI
import UIKit

@MainActor
struct ContentView: View {
    @ObservedObject var store: LightStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedRoom: String?
    @State private var expandedLightID: Light.ID?
    @State private var sheet: Sheet?
    @AppStorage("favorite-scene-ids") private var favoriteSceneData = Data()

    private enum Sheet: Identifiable {
        case connection, sceneCatalog, accessories
        case sceneDetails(HauslichtScene)

        var id: String {
            switch self {
            case .connection: "connection"
            case .sceneCatalog: "scenes"
            case .accessories: "accessories"
            case .sceneDetails(let scene): "scene-\(scene.id)"
            }
        }
    }

    private var scenes: [HauslichtScene] {
        HauslichtScene.all(in: store)
    }

    private var roomNames: RoomNames { RoomNames(store: store) }
    private var rooms: [String] { roomNames.labels }

    private var visibleLights: [Light] {
        guard let selectedRoom else { return store.lights }
        let names = roomNames
        return store.lights.filter { $0.roomName.map(names.label(for:)) == selectedRoom }
    }

    private var visibleScenes: [HauslichtScene] {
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

    private var connectionLabel: (title: String, icon: String) {
        switch store.mode {
        case .demo: ("Demomodus", "sparkles")
        case .connected: ("Home Assistant", "network")
        case .hueBridge: ("Philips Hue", "dot.radiowaves.left.and.right")
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    heading
                    if let message = store.errorMessage {
                        HauslichtMessage(message: message)
                    }
                    if !rooms.isEmpty {
                        roomSelector
                    }
                    quickScenes
                    lights
                    if !store.devices.isEmpty {
                        accessoriesButton
                    }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .background(HauslichtPalette.canvas.ignoresSafeArea())
            .refreshable { await store.reload() }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .connection:
                    ConnectionView(store: store)
                case .sceneCatalog:
                    SceneCatalogView(store: store, favoriteSceneIDs: favoriteBinding)
                case .sceneDetails(let scene):
                    HauslichtSheet(title: "Szene") {
                        SceneDetailView(store: store, scene: scene, favoriteSceneIDs: favoriteBinding)
                    }
                case .accessories:
                    HauslichtSheet(title: "Zubehör") {
                        ForEach(store.devices) { device in
                            let details = [device.kind, device.model].compactMap { $0 }.joined(separator: " · ")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name).font(.headline)
                                if !details.isEmpty {
                                    Text(details).font(.subheadline).foregroundStyle(HauslichtPalette.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(HauslichtPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .task { await store.reload() }
        .onChange(of: store.connectionURL) { _, _ in
            selectedRoom = nil
            expandedLightID = nil
        }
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

    private var heading: some View {
        let switchedOn = store.lights.filter { $0.isAvailable && $0.isOn }.count

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Hauslicht")
                        .font(.system(.largeTitle, design: .serif).bold())
                        .foregroundStyle(HauslichtPalette.ink)
                        .accessibilityAddTraits(.isHeader)

                    Label(connectionLabel.title, systemImage: connectionLabel.icon)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HauslichtPalette.secondary)
                }

                Spacer()

                Button {
                    sheet = .connection
                } label: {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .frame(width: 46, height: 46)
                        .foregroundStyle(HauslichtPalette.accent)
                        .background(HauslichtPalette.surface, in: RoundedRectangle(cornerRadius: 13))
                        .overlay {
                            RoundedRectangle(cornerRadius: 13).strokeBorder(HauslichtPalette.line)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Verbindung einstellen")
            }

            if store.mode == .demo {
                Button {
                    sheet = .connection
                } label: {
                    Label("Geräte verbinden", systemImage: "link")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(HauslichtPalette.accent)
            } else if store.isLoading && store.lights.isEmpty {
                ProgressView("Lade Geräte …")
                    .font(.subheadline)
            } else if !store.lights.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .accessibilityHidden(true)
                    Text(switchedOn == 1 ? "1 Lampe an" : "\(switchedOn) Lampen an")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HauslichtPalette.accent)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var roomSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            HauslichtHeading(title: "Räume")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    roomButton("Alle Räume", room: nil)
                    ForEach(rooms, id: \.self) { room in
                        roomButton(room, room: room)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func roomButton(_ title: String, room: String?) -> some View {
        let isSelected = selectedRoom == room
        return Button {
            selectedRoom = room
            expandedLightID = nil
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .foregroundStyle(isSelected ? HauslichtPalette.onSelection : HauslichtPalette.ink)
                .background(isSelected ? HauslichtPalette.selection : HauslichtPalette.surface,
                            in: RoundedRectangle(cornerRadius: 11))
                .overlay {
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(isSelected ? Color.clear : HauslichtPalette.line)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var quickScenes: some View {
        let visible = visibleScenes
        let favoriteIDs = favoriteSceneIDs
        let identifiers = Set(favoriteIDs)
        let scenesByID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = favoriteIDs.compactMap { scenesByID[$0] }
        let remaining = visible.lazy.filter { !identifiers.contains($0.id) }.prefix(max(0, 8 - pinned.count))
        let quick = pinned + Array(remaining)

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                HauslichtHeading(title: "Szenen")
                Spacer()
                if !scenes.isEmpty {
                    Button {
                        sheet = .sceneCatalog
                    } label: {
                        Label("Alle Szenen", systemImage: "arrow.up.right")
                            .font(.subheadline.weight(.semibold))
                            .labelStyle(.titleAndIcon)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(HauslichtPalette.accent)
                }
            }

            if store.appleHomeAccess != .authorized {
                AppleHomeConnectionControl(store: store)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(HauslichtPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                    .tint(HauslichtPalette.accent)
            }

            if scenes.isEmpty && store.appleHomeAccess == .authorized {
                Text("In Apple Home sind keine Szenen verfügbar.")
                    .font(.subheadline)
                    .foregroundStyle(HauslichtPalette.secondary)
            } else if quick.isEmpty && !scenes.isEmpty {
                Text("Für diesen Raum ist keine Szene hinterlegt.")
                    .font(.subheadline)
                    .foregroundStyle(HauslichtPalette.secondary)
            } else if !quick.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(quick) { scene in
                            QuickSceneTile(store: store, scene: scene, isFavorite: identifiers.contains(scene.id)) {
                                sheet = .sceneDetails(scene)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var lights: some View {
        VStack(alignment: .leading, spacing: 9) {
            HauslichtHeading(title: "Lampen")
            if !visibleLights.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(visibleLights) { light in
                        if light.id != visibleLights.first?.id {
                            Divider().overlay(HauslichtPalette.line).padding(.leading, 52)
                        }
                        LightRow(
                            light: light,
                            roomName: selectedRoom == nil ? light.roomName : nil,
                            isPending: store.isLoading || store.pendingIDs.contains(light.id) || store.recallingSceneID != nil,
                            isExpanded: expandedLightID == light.id,
                            toggleDetails: { expandedLightID = expandedLightID == light.id ? nil : light.id },
                            setPower: { await store.setPower(light, on: $0) },
                            setBrightness: { await store.setBrightness(light, percent: $0) }
                        )
                    }
                }
                .background(HauslichtPalette.surface, in: RoundedRectangle(cornerRadius: 15))
                .overlay {
                    RoundedRectangle(cornerRadius: 15).strokeBorder(HauslichtPalette.line)
                }
                .id(store.connectionURL)
            } else if !store.isLoading {
                ContentUnavailableView(
                    selectedRoom == nil ? "Keine Lampen gefunden" : "Keine Lampen in diesem Raum",
                    systemImage: "lightbulb"
                )
            }
        }
    }

    private var accessoriesButton: some View {
        Button {
            sheet = .accessories
        } label: {
            HStack(spacing: 12) {
                Label("Zubehör", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                Text(store.devices.count, format: .number)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .padding(14)
            .frame(minHeight: 54)
            .foregroundStyle(HauslichtPalette.ink)
            .background(HauslichtPalette.surface, in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13).strokeBorder(HauslichtPalette.line)
            }
        }
        .buttonStyle(.plain)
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

private enum HauslichtPalette {
    static let canvas = adaptive(0xEEF3EF, 0x101A1D)
    static let surface = adaptive(0xFAFCFA, 0x18272A)
    static let ink = adaptive(0x152F2A, 0xEBF6EE)
    static let secondary = adaptive(0x465F57, 0xB0C7BD)
    static let line = adaptive(0xCEDCD3, 0x35504B)
    static let accent = adaptive(0x235C4C, 0x9DE1C1)
    static let selection = adaptive(0x24594A, 0x9DE1C1)
    static let onSelection = adaptive(0xFFFFFF, 0x172E29)
    static let accentWash = adaptive(0xE2F2E8, 0x254437)
    static let scene = rgb(0x183E39)
    static let sceneAccent = rgb(0xF5D798)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            color(traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(uiColor: color(hex))
    }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }
}

private struct HauslichtHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(.title2, design: .serif).bold())
            .foregroundStyle(HauslichtPalette.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct HauslichtMessage: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(HauslichtPalette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(HauslichtPalette.accentWash, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityAddTraits(.updatesFrequently)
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
                    .foregroundStyle(HauslichtPalette.secondary)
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
private struct QuickSceneTile: View {
    @ObservedObject var store: LightStore
    let scene: HauslichtScene
    let isFavorite: Bool
    let showDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Task { await scene.recall(using: store) }
            } label: {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Group {
                            if store.recallingSceneID == scene.actionID {
                                ProgressView().tint(HauslichtPalette.sceneAccent)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(HauslichtPalette.sceneAccent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(width: 20, height: 20, alignment: .leading)
                        Spacer(minLength: 0)
                        if isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(HauslichtPalette.sceneAccent)
                                .accessibilityHidden(true)
                        }
                    }

                    Text(scene.name)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(2, reservesSpace: true)
                    Text(scene.quickDetail)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2, reservesSpace: true)
                }
                .padding(.horizontal, 13)
                .padding(.top, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.isLoading || !store.pendingIDs.isEmpty || store.recallingSceneID != nil)
            .accessibilityLabel("Szene \(scene.name) aktivieren")
            .accessibilityValue(isFavorite ? "Favorit" : "")
            .accessibilityHint(scene.detail)

            Button(action: showDetails) {
                Text("Details")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HauslichtPalette.sceneAccent)
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Details zu \(scene.name)")
        }
        .frame(width: 157)
        .background(HauslichtPalette.scene, in: RoundedRectangle(cornerRadius: 12))
    }
}

@MainActor
private struct HauslichtSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .frame(maxWidth: 620)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(HauslichtPalette.canvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .tint(HauslichtPalette.accent)
    }
}

@MainActor
private struct SceneCatalogView: View {
    @ObservedObject var store: LightStore
    @Binding var favoriteSceneIDs: [HauslichtScene.ID]
    @State private var search = ""
    @State private var room: String?
    @State private var provider: HauslichtScene.Provider?
    @Environment(\.dismiss) private var dismiss

    init(store: LightStore, favoriteSceneIDs: Binding<[HauslichtScene.ID]>) {
        self.store = store
        _provider = State(initialValue: store.appleHomeAccess == .authorized && !store.homeScenes.isEmpty ? .appleHome : nil)
        _favoriteSceneIDs = favoriteSceneIDs
    }

    private var scenes: [HauslichtScene] {
        HauslichtScene.all(in: store)
    }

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
                if providers.count > 1 {
                    Picker("Quelle", selection: $provider) {
                        Text("Alle").tag(nil as HauslichtScene.Provider?)
                        ForEach(providers, id: \.self) { item in
                            Text(item.rawValue).tag(Optional(item))
                        }
                    }
                    .pickerStyle(.segmented)
                }
                if !groups.isEmpty {
                    Picker("Raum oder Zone", selection: $room) {
                        Text("Alle").tag(nil as String?)
                        ForEach(groups, id: \.self) { group in
                            Text(group).tag(Optional(group))
                        }
                    }
                }
                if displayedScenes.isEmpty {
                    ContentUnavailableView("Keine Szenen gefunden", systemImage: "sparkles")
                }
                ForEach(displayedScenes) { scene in
                    NavigationLink {
                        ScrollView {
                            SceneDetailView(store: store, scene: scene, favoriteSceneIDs: $favoriteSceneIDs)
                                .frame(maxWidth: 620)
                                .padding(20)
                                .frame(maxWidth: .infinity)
                        }
                        .background(HauslichtPalette.canvas.ignoresSafeArea())
                        .navigationTitle("Szene")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(scene.name).font(.headline)
                                Text(scene.detail).font(.caption).foregroundStyle(HauslichtPalette.secondary)
                            }
                            Spacer(minLength: 0)
                            if favoriteSceneIDs.contains(scene.id) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(HauslichtPalette.accent)
                                    .accessibilityLabel("Favorit")
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(HauslichtPalette.canvas.ignoresSafeArea())
            .searchable(text: $search, prompt: "Szenen suchen")
            .navigationTitle("Szenen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .onChange(of: groups, initial: true) { _, names in
                if let room, !names.contains(room) {
                    let equivalent = roomNames.label(for: room)
                    self.room = names.contains(equivalent) ? equivalent : nil
                }
            }
            .onChange(of: providers, initial: true) { _, choices in
                if let provider, !choices.contains(provider) {
                    self.provider = nil
                }
            }
        }
        .tint(HauslichtPalette.accent)
    }
}

@MainActor
private struct SceneDetailView: View {
    @ObservedObject var store: LightStore
    let scene: HauslichtScene
    @Binding var favoriteSceneIDs: [HauslichtScene.ID]

    private var isFavorite: Bool { favoriteSceneIDs.contains(scene.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(scene.name)
                        .font(.system(.title, design: .serif).bold())
                        .foregroundStyle(HauslichtPalette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(scene.detail)
                        .foregroundStyle(HauslichtPalette.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    if isFavorite {
                        favoriteSceneIDs.removeAll { $0 == scene.id }
                    } else {
                        favoriteSceneIDs.insert(scene.id, at: 0)
                    }
                } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.title3)
                        .foregroundStyle(HauslichtPalette.accent)
                        .frame(width: 44, height: 44)
                        .background(HauslichtPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12).strokeBorder(HauslichtPalette.line)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite ? "Aus Favoriten entfernen" : "Als Favorit markieren")
            }
            Button {
                Task { await scene.recall(using: store) }
            } label: {
                Group {
                    if store.recallingSceneID == scene.actionID {
                        ProgressView("Szene wird aktiviert …")
                    } else {
                        Label("Szene aktivieren", systemImage: "play.fill")
                    }
                }
                .foregroundStyle(HauslichtPalette.onSelection)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(HauslichtPalette.selection)
            .disabled(store.isLoading || !store.pendingIDs.isEmpty || store.recallingSceneID != nil)
            if let message = store.errorMessage {
                HauslichtMessage(message: message)
            }
            if case let .appleHome(homeScene) = scene {
                deviceSettings(for: homeScene)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func deviceSettings(for homeScene: AppleHomeScene) -> some View {
        let groups = Dictionary(grouping: homeScene.settings, by: \.roomName)
        let rooms = groups.keys.sorted {
            switch ($0, $1) {
            case let (left?, right?): left.localizedStandardCompare(right) == .orderedAscending
            case (_?, nil): true
            default: false
            }
        }

        return VStack(alignment: .leading, spacing: 14) {
            HauslichtHeading(title: "Geräteeinstellungen")
            ForEach(rooms, id: \.self) { room in
                VStack(alignment: .leading, spacing: 6) {
                    if let room {
                        Text(room)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(HauslichtPalette.secondary)
                            .accessibilityAddTraits(.isHeader)
                    }
                    accessoryCards(for: groups[room] ?? [])
                }
            }
            if homeScene.actionCount == 0 {
                Text("Die Szene enthält keine Geräteaktionen.")
                    .font(.subheadline)
                    .foregroundStyle(HauslichtPalette.secondary)
            } else if homeScene.actionCount > homeScene.settings.count {
                Text("Weitere Aktionen führt Apple Home beim Aktivieren der Szene aus.")
                    .font(.subheadline)
                    .foregroundStyle(HauslichtPalette.secondary)
            }
        }
    }

    private func accessoryCards(for settings: [AppleHomeSceneSetting]) -> some View {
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
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(values) { setting in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(setting.title)
                                .font(.subheadline)
                                .foregroundStyle(HauslichtPalette.secondary)
                            Spacer(minLength: 0)
                            Text(setting.value)
                                .font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .foregroundStyle(HauslichtPalette.ink)
                .padding(12)
                .background(HauslichtPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .contain)
            }
        }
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
                                .foregroundStyle(HauslichtPalette.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                .tint(HauslichtPalette.selection)
                .disabled(isPending || !light.isAvailable)
            }

            if canDim && isExpanded {
                brightnessControl
                    .padding(.leading, 41)
                    .padding(.bottom, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onChange(of: light.isOn) { _, _ in draftBrightness = nil }
        .onChange(of: light.isAvailable) { _, _ in draftBrightness = nil }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded { draftBrightness = nil }
        }
    }

    private var lightLabel: some View {
        HStack(spacing: 9) {
            Image(systemName: light.isOn && light.isAvailable ? "lightbulb.fill" : "lightbulb")
                .font(.subheadline.weight(.medium))
                .frame(width: 33, height: 33)
                .foregroundStyle(HauslichtPalette.accent)
                .background(HauslichtPalette.accentWash, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(light.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HauslichtPalette.ink)
                Text([roomName, status].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(HauslichtPalette.secondary)
            }
            .multilineTextAlignment(.leading)

            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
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
            .foregroundStyle(HauslichtPalette.secondary)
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
            .tint(HauslichtPalette.accent)

            if let draftBrightness, draftBrightness != brightness {
                Button("Helligkeit übernehmen") {
                    Task {
                        await setBrightness(draftBrightness)
                        self.draftBrightness = nil
                    }
                }
                .buttonStyle(.bordered)
                .tint(HauslichtPalette.accent)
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
            .tint(HauslichtPalette.accent)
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
