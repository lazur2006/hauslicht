import Combine
import Foundation
import Security

struct Light: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    var roomName: String? = nil
    var isOn: Bool
    var brightnessPercent: Int?
    let isAvailable: Bool
    let supportsDimming: Bool
    var hueLegacyID: String? = nil
    var hueHardwareID: String? = nil
    var modelID: String? = nil
    var colorTemperature: Int? = nil
    var xy: HueColorPoint? = nil
    var hueBrightness: Double? = nil
}

struct OwnScene: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let targets: [HueSceneTarget]
}

@MainActor
final class LightStore: ObservableObject {
    enum Mode: Hashable {
        case demo
        case hueBridge
    }

    @Published private(set) var lights = LightStore.demoLights
    @Published private(set) var scenes: [HueScene] = []
    @Published private(set) var devices: [HueDevice] = []
    @Published private(set) var ownScenes: [OwnScene] = []
    @Published private(set) var mode: Mode = .demo
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var pendingIDs: Set<Light.ID> = []
    @Published private(set) var recallingSceneID: String?

    private let hueClient = HueClient()
    private var connection: HueConnection?
    private var connectionID = UUID()

    var connectionURL: String? { connection?.host }

    private var isIdle: Bool {
        !isLoading && pendingIDs.isEmpty && recallingSceneID == nil
    }

    init() {
        if let saved = HueConnectionKeychain.load() {
            connection = saved
            mode = .hueBridge
            lights = []
        }
        do {
            ownScenes = try OwnSceneArchive.load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }

    func reload() async {
        guard let connection, isIdle else { return }
        let currentID = connectionID
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            let snapshot = try await hueClient.snapshot(from: connection)
            guard connectionID == currentID, !Task.isCancelled else { return }
            apply(snapshot)
        } catch {
            show(error, for: currentID)
        }
    }

    func connectToHue(host: String) async -> Bool {
        guard isIdle else { return false }
        let currentID = connectionID
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            let candidate = try await hueClient.pair(host: host)
            let snapshot = try await hueClient.snapshot(from: candidate)
            guard connectionID == currentID, !Task.isCancelled else { return false }
            try HueConnectionKeychain.save(candidate)
            connection = candidate
            apply(snapshot)
            mode = .hueBridge
            return true
        } catch {
            show(error, for: currentID)
            return false
        }
    }

    func disconnect() {
        guard connection != nil, isIdle else { return }
        do {
            try HueConnectionKeychain.delete()
            connectionID = UUID()
            connection = nil
            lights = Self.demoLights
            scenes = []
            devices = []
            mode = .demo
            clearError()
        } catch {
            show(error, for: connectionID)
        }
    }

    func recall(_ scene: HueScene) async {
        guard let connection, isIdle,
              let selected = scenes.first(where: { $0.id == scene.id }) else { return }
        let currentID = connectionID
        recallingSceneID = selected.id
        clearError()
        defer { finishRecalling(for: currentID) }

        do {
            try await hueClient.recallScene(id: selected.id, isSmart: selected.isSmart, at: connection)
            let snapshot = try await hueClient.snapshot(from: connection)
            guard connectionID == currentID, !Task.isCancelled else { return }
            apply(snapshot)
        } catch {
            show(error, for: currentID)
        }
    }

    func importOwnScenes(_ data: Data) throws {
        let imported = try OwnSceneArchive.decode(data)
        let updated = Dictionary((ownScenes + imported).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        try saveOwnScenes(Array(updated.values))
    }

    func captureScene(name: String, lightIDs: Set<Light.ID>) async throws {
        guard let connection else { throw OwnSceneError.bridgeRequired }
        guard isIdle else { throw OwnSceneError.busy }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw OwnSceneError.nameRequired }
        guard !lightIDs.isEmpty else { throw OwnSceneError.noTargets }

        let currentID = connectionID
        isLoading = true
        defer { finishLoading(for: currentID) }
        let snapshot = try await hueClient.snapshot(from: connection)
        try Task.checkCancellation()
        guard connectionID == currentID else { throw OwnSceneError.bridgeRequired }

        apply(snapshot)
        let selected = try resolveLights(lightIDs.sorted(), in: snapshot.lights)
        let targets = selected.map { light in
            HueSceneTarget(
                lightID: light.id,
                on: light.isOn,
                brightness: light.isOn ? light.hueBrightness : nil,
                colorTemperature: light.isOn ? light.colorTemperature : nil,
                xy: light.isOn ? light.xy : nil
            )
        }
        let scene = OwnScene(id: UUID(), name: name, targets: targets)
        try saveOwnScenes(ownScenes + [scene])
    }

    func deleteOwnScene(_ scene: OwnScene) throws {
        guard recallingSceneID != scene.id.uuidString else { throw OwnSceneError.busy }
        try saveOwnScenes(ownScenes.filter { $0.id != scene.id })
    }

    func recall(_ scene: OwnScene) async {
        guard let connection, isIdle,
              let selected = ownScenes.first(where: { $0.id == scene.id }) else { return }
        let currentID = connectionID
        recallingSceneID = selected.id.uuidString
        clearError()
        defer { finishRecalling(for: currentID) }

        do {
            let snapshot = try await hueClient.snapshot(from: connection)
            guard connectionID == currentID, !Task.isCancelled else { return }
            apply(snapshot)
            let resolved = try resolveLights(selected.targets.map(\.lightID), in: snapshot.lights)
            let unsupported = zip(selected.targets, resolved).compactMap { target, light in
                target.brightness != nil && !light.supportsDimming ? light.name : nil
            }
            guard unsupported.isEmpty else { throw OwnSceneError.cannotDim(unsupported) }

            var failed: [String] = []
            for (index, (target, light)) in zip(selected.targets, resolved).enumerated() {
                if index > 0 {
                    try await Task.sleep(for: .milliseconds(100))
                }
                try Task.checkCancellation()
                let resolvedTarget = HueSceneTarget(
                    lightID: light.id, on: target.on, brightness: target.brightness,
                    colorTemperature: target.colorTemperature, xy: target.xy
                )
                do {
                    try await hueClient.apply(resolvedTarget, at: connection)
                } catch {
                    try Task.checkCancellation()
                    failed.append(light.name)
                }
            }

            var didRefresh = false
            do {
                let updated = try await hueClient.snapshot(from: connection)
                guard connectionID == currentID, !Task.isCancelled else { return }
                apply(updated)
                didRefresh = true
            } catch {
                try Task.checkCancellation()
            }
            if !failed.isEmpty {
                throw OwnSceneError.activationFailed(failed, total: selected.targets.count)
            }
            if !didRefresh {
                throw OwnSceneError.refreshAfterActivation
            }
        } catch {
            show(error, for: currentID)
        }
    }

    func setPower(_ light: Light, on: Bool) async {
        await update(light.id, on: on, brightness: nil)
    }

    func setBrightness(_ light: Light, percent: Int) async {
        let brightness = min(100, max(0, percent))
        await update(light.id, on: brightness > 0, brightness: brightness)
    }

    private func update(_ id: Light.ID, on: Bool, brightness: Int?) async {
        guard !isLoading, recallingSceneID == nil, !pendingIDs.contains(id),
              let index = lights.firstIndex(where: { $0.id == id }), lights[index].isAvailable,
              brightness == nil || lights[index].supportsDimming else { return }

        guard let connection else {
            applyPower(at: index, on: on, brightness: brightness)
            return
        }

        let currentID = connectionID
        clearError()
        pendingIDs.insert(id)
        defer {
            if connectionID == currentID {
                pendingIDs.remove(id)
            }
        }
        do {
            try await hueClient.setLight(id: id, on: on, brightness: brightness, at: connection)
            guard connectionID == currentID, !Task.isCancelled,
                  let currentIndex = lights.firstIndex(where: { $0.id == id }) else { return }
            applyPower(at: currentIndex, on: on, brightness: brightness)
        } catch {
            show(error, for: currentID)
        }
    }

    private func resolveLights(_ ids: [Light.ID], in availableLights: [Light]) throws -> [Light] {
        let byID = Dictionary(
            availableLights.map { ($0.id.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let found = ids.compactMap { byID[$0.lowercased()] }
        let missingCount = ids.count - found.count
        let unreachable = found.filter { !$0.isAvailable }.map(\.name)
        guard missingCount == 0 && unreachable.isEmpty else {
            throw OwnSceneError.unavailableTargets(missing: missingCount, unreachable: unreachable)
        }
        return found
    }

    private func saveOwnScenes(_ scenes: [OwnScene]) throws {
        let ordered = scenes.sorted { first, second in
            let comparison = first.name.localizedStandardCompare(second.name)
            return comparison == .orderedSame ? first.id.uuidString < second.id.uuidString : comparison == .orderedAscending
        }
        try OwnSceneArchive.save(ordered)
        ownScenes = ordered
    }

    private func apply(_ snapshot: HueSnapshot) {
        lights = snapshot.lights
        scenes = snapshot.scenes
        devices = snapshot.devices
    }

    private func applyPower(at index: Int, on: Bool, brightness: Int?) {
        lights[index].isOn = on
        if let brightness, on {
            lights[index].brightnessPercent = brightness
            lights[index].hueBrightness = Double(brightness)
        }
    }

    private func finishLoading(for id: UUID) {
        if connectionID == id { isLoading = false }
    }

    private func finishRecalling(for id: UUID) {
        if connectionID == id { recallingSceneID = nil }
    }

    private func show(_ error: Error, for id: UUID) {
        guard connectionID == id, !Task.isCancelled, !(error is CancellationError) else { return }
        errorMessage = (error as? LocalizedError)?.errorDescription
            ?? "Die Hue Bridge hat eine unerwartete Antwort gesendet. Prüfe die Bridge-Adresse."
    }

    private static let demoLights = [
        Light(id: "light.demo_wohnzimmer", name: "Wohnzimmer", isOn: true, brightnessPercent: 72,
              isAvailable: true, supportsDimming: true),
        Light(id: "light.demo_kuche", name: "Küche", isOn: true, brightnessPercent: 38,
              isAvailable: true, supportsDimming: true),
        Light(id: "light.demo_flur", name: "Flur", isOn: false, brightnessPercent: 58,
              isAvailable: true, supportsDimming: true),
        Light(id: "light.demo_schlafzimmer", name: "Schlafzimmer", isOn: false, brightnessPercent: 24,
              isAvailable: true, supportsDimming: true),
    ]
}

private enum OwnSceneArchive {
    static func decode(_ data: Data) throws -> [OwnScene] {
        guard let scenes = try? JSONDecoder().decode([OwnScene].self, from: data),
              Set(scenes.map(\.id)).count == scenes.count,
              scenes.allSatisfy(isValid) else {
            throw OwnSceneError.invalidArchive
        }
        return scenes
    }

    static func load() throws -> [OwnScene] {
        do {
            let data = try Data(contentsOf: url())
            return try decode(data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw OwnSceneError.storage
        }
    }

    static func save(_ scenes: [OwnScene]) throws {
        guard scenes.allSatisfy(isValid) else { throw OwnSceneError.invalidArchive }
        do {
            let location = try url()
            try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(scenes)
            try data.write(to: location, options: [.atomic, .completeFileProtection])
        } catch {
            throw OwnSceneError.storage
        }
    }

    private static func isValid(_ scene: OwnScene) -> Bool {
        !scene.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !scene.targets.isEmpty
            && Set(scene.targets.map { $0.lightID.lowercased() }).count == scene.targets.count
            && scene.targets.allSatisfy(\.isValid)
    }

    private static func url() throws -> URL {
        guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw OwnSceneError.storage
        }
        return directory.appendingPathComponent("Hauslicht", isDirectory: true)
            .appendingPathComponent("own-scenes.json")
    }
}

private enum HueConnectionKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Hauslicht",
         kSecAttrAccount as String: "hue-bridge"]
    }

    static func load() -> HueConnection? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(HueConnection.self, from: data)
    }

    static func save(_ connection: HueConnection) throws {
        let data = try JSONEncoder().encode(connection)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { throw OwnSceneError.keychain }
        } else if status != errSecSuccess {
            throw OwnSceneError.keychain
        }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw OwnSceneError.keychain }
    }
}

private enum OwnSceneError: LocalizedError {
    case keychain
    case bridgeRequired
    case busy
    case nameRequired
    case noTargets
    case invalidArchive
    case storage
    case unavailableTargets(missing: Int, unreachable: [String])
    case cannotDim([String])
    case activationFailed([String], total: Int)
    case refreshAfterActivation

    var errorDescription: String? {
        switch self {
        case .keychain:
            "Die Hue-Zugangsdaten konnten im iPhone-Schlüsselbund nicht geändert werden."
        case .bridgeRequired:
            "Verbinde Hauslicht mit deiner Hue Bridge."
        case .busy:
            "Warte, bis die aktuelle Hue-Aktion abgeschlossen ist."
        case .nameRequired:
            "Gib der Szene einen Namen."
        case .noTargets:
            "Wähle mindestens eine Lampe für die Szene."
        case .invalidArchive:
            "Die Datei enthält keine gültige Liste eigener Szenen."
        case .storage:
            "Die eigenen Szenen konnten auf dem iPhone nicht gelesen oder gespeichert werden."
        case let .unavailableTargets(missing, unreachable):
            "Die Szene kann nur mit erreichbaren Zielgeräten verwendet werden. "
                + [missing > 0 ? "\(missing) auf der Bridge nicht gefunden." : nil,
                   unreachable.isEmpty ? nil : "Nicht erreichbar \(unreachable.joined(separator: ", "))."]
                    .compactMap { $0 }.joined(separator: " ")
        case let .cannotDim(lights):
            "Diese Zielgeräte unterstützen keine Helligkeitseinstellung \(lights.joined(separator: ", "))."
        case let .activationFailed(failed, total):
            "\(total - failed.count) von \(total) Zielgeräten haben die Szene übernommen. Fehlgeschlagen bei \(failed.joined(separator: ", "))."
        case .refreshAfterActivation:
            "Die Szene wurde aktiviert. Der aktuelle Lampenstatus konnte anschließend nicht geladen werden."
        }
    }
}
