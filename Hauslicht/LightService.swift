import Combine
import CryptoKit
import Foundation
import OSLog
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

    var bridgeMarker: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(self)) ?? Data(id.uuidString.utf8)
        let digest = Data(SHA256.hash(data: data).prefix(9)).base64EncodedString()
        return Self.markerPrefix + digest.replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }

    var targetIDs: Set<String> { Set(targets.map { $0.lightID.lowercased() }) }

    static let markerPrefix = "hl1-"
}

struct RaySiriSceneReference: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let groupName: String?
    fileprivate let isSmart: Bool

    fileprivate static let huePrefix = "hue:"
}

struct RaySiriLightReference: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let roomName: String?
    let supportsDimming: Bool

    fileprivate init(_ light: Light) {
        id = light.id
        name = light.name
        roomName = light.roomName
        supportsDimming = light.supportsDimming
    }
}

enum RaySiriLightError: Error {
    case lightMissing
    case lightUnavailable
    case dimmingUnsupported
    case invalidBrightness
}

@MainActor
final class LightStore: ObservableObject {
    static let shared = LightStore()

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
    private let sceneLog = Logger(subsystem: "afterglow.ray", category: "HueScenes")
    private var connection: HueConnection?
    private var connectionID = UUID()
    private var lightRevision = UUID()
    private var sceneCatalogRevision = 0
    private var sceneGroups: [HueSceneGroup] = []
    private var mirroredScenes: [HueScene] = []
    private var siriCatalog: RaySiriCatalog?
    private var obsoleteSceneMarkers: Set<String> = []
    private var sceneSyncPending = false
    private var sceneSyncTask: Task<Void, Never>?
    private var statusRefreshTask: Task<Void, Never>?

    var connectionURL: String? { connection?.host }

    private var isIdle: Bool {
        !isLoading && pendingIDs.isEmpty && recallingSceneID == nil
    }

    init() {
        if let saved = HueConnectionKeychain.load() {
            connection = saved
            siriCatalog = RaySiriCatalog.load(for: saved)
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
        let catalogRevision = sceneCatalogRevision
        startLightCommand()
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            let snapshot = try await hueClient.snapshot(from: connection)
            guard connectionID == currentID, !Task.isCancelled else { return }
            apply(snapshot, catalogRevision: catalogRevision)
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
            resetSceneCatalog()
            connectionID = UUID()
            connection = candidate
            apply(snapshot, catalogRevision: sceneCatalogRevision)
            mode = .hueBridge
            isLoading = false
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
            resetSceneCatalog()
            connection = nil
            lights = Self.demoLights
            scenes = []
            devices = []
            mode = .demo
            clearError()
            RayAppShortcuts.updateAppShortcutParameters()
        } catch {
            show(error, for: connectionID)
        }
    }

    func recall(_ scene: HueScene) async {
        guard let connection, isIdle,
              let selected = scenes.first(where: { $0.id == scene.id }) else { return }
        let currentID = connectionID
        do {
            try await activateBridgeScene(id: selected.id, isSmart: selected.isSmart, at: connection)
        } catch {
            show(error, for: currentID)
        }
    }

    func siriScenes() async throws -> [RaySiriSceneReference] {
        let catalog: RaySiriCatalog?
        do {
            catalog = try await availableSiriCatalog()
        } catch {
            try Task.checkCancellation()
            guard !ownScenes.isEmpty else { throw error }
            catalog = nil
        }
        let local = ownScenes.map { scene in
            RaySiriSceneReference(id: scene.id.uuidString, name: scene.name, groupName: nil, isSmart: false)
        }
        return local + (catalog?.scenes ?? [])
    }

    func siriLights() async throws -> [RaySiriLightReference] {
        try await availableSiriCatalog()?.lights ?? []
    }

    func activateSiriScene(id: String) async throws {
        if let ownID = UUID(uuidString: id) {
            try await activateOwnScene(id: ownID)
            return
        }
        guard let connection else { throw OwnSceneError.bridgeRequired }
        guard isIdle else { throw OwnSceneError.busy }
        let key = id.lowercased()
        guard key.hasPrefix(RaySiriSceneReference.huePrefix) else { throw OwnSceneError.sceneMissing }
        let currentID = connectionID
        let catalog = try await availableSiriCatalog()
        guard connectionID == currentID else { throw OwnSceneError.bridgeRequired }
        guard let selected = catalog?.scenes.first(where: { $0.id == key }) else {
            throw OwnSceneError.sceneMissing
        }
        let resourceID = String(key.dropFirst(RaySiriSceneReference.huePrefix.count))
        try await activateBridgeScene(id: resourceID, isSmart: selected.isSmart, at: connection)
    }

    private func activateBridgeScene(id: String, isSmart: Bool, at connection: HueConnection) async throws {
        guard isIdle else { throw OwnSceneError.busy }
        try Task.checkCancellation()
        let currentID = connectionID
        recallingSceneID = id
        startLightCommand()
        clearError()
        defer { finishRecalling(for: currentID) }

        try await hueClient.recallScene(id: id, isSmart: isSmart, at: connection)
        try Task.checkCancellation()
        guard connectionID == currentID else { throw OwnSceneError.bridgeRequired }
        refreshStatusAfterRecall(at: connection)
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
        let catalogRevision = sceneCatalogRevision
        startLightCommand()
        isLoading = true
        defer { finishLoading(for: currentID) }
        let snapshot = try await hueClient.snapshot(from: connection)
        try Task.checkCancellation()
        guard connectionID == currentID else { throw OwnSceneError.bridgeRequired }

        apply(snapshot, catalogRevision: catalogRevision)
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
        guard connection != nil, isIdle, ownScenes.contains(where: { $0.id == scene.id }) else { return }
        let currentID = connectionID
        do {
            try await activateOwnScene(id: scene.id)
        } catch {
            show(error, for: currentID)
        }
    }

    func activateOwnScene(id: OwnScene.ID) async throws {
        guard let connection else { throw OwnSceneError.bridgeRequired }
        guard isIdle else { throw OwnSceneError.busy }
        guard let selected = ownScenes.first(where: { $0.id == id }) else { throw OwnSceneError.sceneMissing }
        try Task.checkCancellation()
        let currentID = connectionID
        recallingSceneID = id.uuidString
        startLightCommand()
        clearError()
        defer { finishRecalling(for: currentID) }

        // Siri can start ray before any view has loaded the Hue catalogue.
        if lights.isEmpty {
            let catalogRevision = sceneCatalogRevision
            let snapshot = try await hueClient.snapshot(from: connection)
            try Task.checkCancellation()
            apply(snapshot, catalogRevision: catalogRevision)
        }

        var reloadCatalog = false
        defer { refreshStatusAfterRecall(at: connection, reloadCatalog: reloadCatalog) }
        if let native = mirroredScene(for: selected) {
            do {
                let start = Date()
                try await hueClient.recallScene(id: native.id, at: connection)
                try Task.checkCancellation()
                let elapsed = Int(Date().timeIntervalSince(start) * 1_000)
                sceneLog.notice("Native Hue scene acknowledged in \(elapsed, privacy: .public) ms")
                applySceneTargets(selected.targets)
                return
            } catch HueError.unsupportedBridge, HueError.requestRejected {
                // Reconcile before recreating a scene. A rejection can also be transient.
                reloadCatalog = true
            }
        }
        try await recallUsingLightCommands(selected, at: connection)
    }

    private func recallUsingLightCommands(_ scene: OwnScene, at connection: HueConnection) async throws {
        let resolved = try resolveLights(scene.targets.map(\.lightID), in: lights)
        let unsupported = zip(scene.targets, resolved).compactMap { target, light in
            let onlySwitchesOff = target.brightness == 0 && target.on == false
            return target.brightness != nil && !onlySwitchesOff && !light.supportsDimming ? light.name : nil
        }
        guard unsupported.isEmpty else { throw OwnSceneError.cannotDim(unsupported) }

        var failed: [String] = []
        var succeeded: [HueSceneTarget] = []
        for (index, (target, light)) in zip(scene.targets, resolved).enumerated() {
            if index > 0 { try await Task.sleep(for: .milliseconds(100)) }
            try Task.checkCancellation()
            do {
                let resolvedTarget = HueSceneTarget(lightID: light.id, on: target.on, brightness: target.brightness,
                                                    colorTemperature: target.colorTemperature, xy: target.xy)
                try await hueClient.apply(resolvedTarget, at: connection)
                succeeded.append(resolvedTarget)
            } catch {
                try Task.checkCancellation()
                failed.append(light.name)
            }
        }
        applySceneTargets(succeeded)
        if !failed.isEmpty { throw OwnSceneError.activationFailed(failed, total: scene.targets.count) }
    }

    func setPower(_ light: Light, on: Bool) async {
        await update(light.id, on: on, brightness: nil)
    }

    func turnOffAllLights() async throws {
        guard let connection else { throw OwnSceneError.bridgeRequired }
        guard isIdle else { throw OwnSceneError.busy }
        try Task.checkCancellation()
        let currentID = connectionID
        startLightCommand()
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        try await hueClient.turnOffAllLights(at: connection)
        try Task.checkCancellation()
        for index in lights.indices where lights[index].isAvailable {
            applyPower(at: index, on: false, brightness: nil)
        }
        refreshStatusAfterRecall(at: connection)
    }

    func setBrightness(_ light: Light, percent: Int) async {
        let brightness = min(100, max(0, percent))
        await update(light.id, on: brightness > 0, brightness: brightness)
    }

    func controlSiriLight(id: String, on: Bool, brightness: Int? = nil) async throws {
        guard let connection else { throw OwnSceneError.bridgeRequired }
        guard isIdle else { throw OwnSceneError.busy }
        guard brightness.map({ (0...100).contains($0) }) ?? true else {
            throw RaySiriLightError.invalidBrightness
        }
        let currentID = connectionID
        let key = id.lowercased()
        let catalog = try await availableSiriCatalog()
        guard connectionID == currentID else { throw OwnSceneError.bridgeRequired }
        guard isIdle else { throw OwnSceneError.busy }
        guard let selected = catalog?.lights.first(where: { $0.id.lowercased() == key }) else {
            throw RaySiriLightError.lightMissing
        }
        let currentLight = lights.first { $0.id == selected.id }
        guard currentLight?.isAvailable ?? true else { throw RaySiriLightError.lightUnavailable }
        let shouldTurnOn = on && brightness != 0
        if shouldTurnOn, brightness != nil, !selected.supportsDimming {
            throw RaySiriLightError.dimmingUnsupported
        }
        try await sendLightUpdate(selected.id, on: shouldTurnOn, brightness: brightness, at: connection)
        if currentLight == nil { refreshStatusAfterRecall(at: connection) }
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
        do {
            try await sendLightUpdate(id, on: on, brightness: brightness, at: connection)
        } catch {
            show(error, for: currentID)
        }
    }

    private func sendLightUpdate(_ id: Light.ID, on: Bool, brightness: Int?, at connection: HueConnection) async throws {
        try Task.checkCancellation()
        let currentID = connectionID
        startLightCommand()
        clearError()
        pendingIDs.insert(id)
        defer {
            if connectionID == currentID {
                pendingIDs.remove(id)
            }
        }
        try await hueClient.setLight(id: id, on: on, brightness: brightness, at: connection)
        try Task.checkCancellation()
        guard connectionID == currentID else { throw OwnSceneError.bridgeRequired }
        if let currentIndex = lights.firstIndex(where: { $0.id == id }) {
            applyPower(at: currentIndex, on: on, brightness: brightness)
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
        let currentMarkers = Set(ordered.map(\.bridgeMarker))
        obsoleteSceneMarkers.formUnion(Set(ownScenes.map(\.bridgeMarker)).subtracting(currentMarkers))
        obsoleteSceneMarkers.subtract(currentMarkers)
        ownScenes = ordered
        RayAppShortcuts.updateAppShortcutParameters()
        scheduleSceneSync()
    }

    private func apply(_ snapshot: HueSnapshot, catalogRevision: Int) {
        lights = snapshot.lights
        devices = snapshot.devices
        if let connection { updateSiriCatalog(from: snapshot, at: connection) }
        if catalogRevision == sceneCatalogRevision {
            let grouped = Dictionary(grouping: snapshot.scenes, by: Self.isMirroredScene)
            scenes = grouped[false] ?? []
            mirroredScenes = grouped[true] ?? []
            sceneGroups = snapshot.groups
        }
        scheduleSceneSync()
    }

    nonisolated private static func isMirroredScene(_ scene: HueScene) -> Bool {
        scene.appData?.count == 16 && scene.appData?.hasPrefix(OwnScene.markerPrefix) == true
    }

    private func availableSiriCatalog() async throws -> RaySiriCatalog? {
        guard let connection else { return nil }
        if let siriCatalog { return siriCatalog }
        let currentID = connectionID
        let snapshot = try await hueClient.snapshot(from: connection)
        try Task.checkCancellation()
        guard connectionID == currentID else { throw OwnSceneError.bridgeRequired }
        if siriCatalog == nil { updateSiriCatalog(from: snapshot, at: connection) }
        return siriCatalog
    }

    private func updateSiriCatalog(from snapshot: HueSnapshot, at connection: HueConnection) {
        let references = snapshot.scenes.filter { !Self.isMirroredScene($0) }.map { scene in
            RaySiriSceneReference(id: RaySiriSceneReference.huePrefix + scene.id.lowercased(), name: scene.name,
                                 groupName: scene.groupName, isSmart: scene.isSmart)
        }
        let current = RaySiriCatalog(certificateDigest: connection.certificateDigest, scenes: references,
                                     lights: snapshot.lights.map(RaySiriLightReference.init))
        guard current != siriCatalog else { return }
        siriCatalog = current
        current.save()
        RayAppShortcuts.updateAppShortcutParameters()
    }

    private func resetSceneCatalog() {
        sceneSyncTask?.cancel()
        sceneSyncTask = nil
        statusRefreshTask?.cancel()
        statusRefreshTask = nil
        sceneSyncPending = false
        sceneGroups = []
        mirroredScenes = []
        siriCatalog = nil
        RaySiriCatalog.remove()
        obsoleteSceneMarkers = []
        sceneCatalogRevision += 1
    }

    private func mirroredScene(for scene: OwnScene) -> HueScene? {
        let marker = scene.bridgeMarker
        let lightIDs = scene.targetIDs
        return mirroredScenes.first { copy in
            copy.appData == marker && copy.targetLightIDs == lightIDs
                && sceneGroups.contains { $0.id == copy.groupID && $0.lightIDs == lightIDs }
        }
    }

    private func scheduleSceneSync() {
        sceneSyncPending = true
        guard sceneSyncTask == nil, recallingSceneID == nil, let connection else { return }
        let currentID = connectionID
        sceneSyncTask = Task { [weak self] in
            guard let self else { return }
            defer { if connectionID == currentID { sceneSyncTask = nil } }
            while sceneSyncPending && recallingSceneID == nil && !Task.isCancelled {
                sceneSyncPending = false
                await syncScenes(at: connection, connectionID: currentID)
            }
        }
    }

    private func syncScenes(at connection: HueConnection, connectionID currentID: UUID) async {
        let availableLightIDs = Set(lights.map { $0.id.lowercased() })
        for scene in ownScenes where mirroredScene(for: scene) == nil {
            if recallingSceneID != nil { sceneSyncPending = true; return }
            guard !Task.isCancelled, connectionID == currentID else { return }
            let lightIDs = scene.targetIDs
            guard ownScenes.contains(scene), lightIDs.isSubset(of: availableLightIDs),
                  scene.targets.allSatisfy({ $0.on != nil && ($0.brightness != 0 || $0.on == false) }) else { continue }
            do {
                let group: HueSceneGroup
                if let matching = sceneGroups.first(where: { $0.lightIDs == lightIDs }) {
                    group = matching
                } else {
                    let suffix = SHA256.hash(data: Data(lightIDs.sorted().joined().utf8)).prefix(3)
                        .map { String(format: "%02x", $0) }.joined()
                    group = try await hueClient.createSceneZone(
                        name: "ray · \(lightIDs.count) · \(suffix)", lightIDs: lightIDs, at: connection
                    )
                    guard !Task.isCancelled, connectionID == currentID else { return }
                    sceneGroups.append(group)
                    sceneCatalogRevision += 1
                }
                if recallingSceneID != nil { sceneSyncPending = true; return }
                guard ownScenes.contains(scene) else { continue }
                let marker = scene.bridgeMarker
                let id = try await hueClient.createScene(
                    name: scene.name, appData: marker, group: group, targets: scene.targets, at: connection
                )
                guard !Task.isCancelled, connectionID == currentID else { return }
                mirroredScenes.append(HueScene(id: id, name: scene.name, groupName: group.name, isSmart: false,
                                               appData: marker, groupID: group.id, targetLightIDs: lightIDs))
                sceneCatalogRevision += 1
                sceneLog.notice("Prepared Hue scene with \(lightIDs.count, privacy: .public) lights")
            } catch {
                guard !Task.isCancelled, connectionID == currentID else { return }
                sceneLog.error("Could not prepare Hue scene: \(error.localizedDescription, privacy: .public)")
                if let hueError = error as? HueError,
                   [.unreachable, .authorization, .certificateMismatch].contains(hueError) { return }
            }
        }
        for scene in mirroredScenes where obsoleteSceneMarkers.contains(scene.appData ?? "") {
            if recallingSceneID != nil { sceneSyncPending = true; return }
            guard !Task.isCancelled, connectionID == currentID else { return }
            do {
                try await hueClient.deleteScene(id: scene.id, at: connection)
                guard !Task.isCancelled, connectionID == currentID else { return }
                mirroredScenes.removeAll { $0.id == scene.id }
                sceneCatalogRevision += 1
            } catch {
                continue
            }
        }
        obsoleteSceneMarkers.formIntersection(Set(mirroredScenes.compactMap(\.appData)))
    }

    private func startLightCommand() {
        lightRevision = UUID()
        statusRefreshTask?.cancel()
        statusRefreshTask = nil
    }

    private func applySceneTargets(_ targets: [HueSceneTarget]) {
        let byID = Dictionary(uniqueKeysWithValues: targets.map { ($0.lightID.lowercased(), $0) })
        lights = lights.map { light in
            guard light.isAvailable, let target = byID[light.id.lowercased()] else { return light }
            var updated = light
            if let on = target.on { updated.isOn = on }
            if let brightness = target.brightness, brightness > 0 {
                updated.brightnessPercent = Int(brightness.rounded())
                updated.hueBrightness = brightness
            }
            if let mirek = target.colorTemperature {
                updated.colorTemperature = mirek
                updated.xy = nil
            }
            if let xy = target.xy {
                updated.xy = xy
                updated.colorTemperature = nil
            }
            return updated
        }
    }

    private func refreshStatusAfterRecall(at connection: HueConnection, reloadCatalog: Bool = false) {
        let revision = lightRevision
        let currentID = connectionID
        statusRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(500))
                guard let self, connectionID == currentID, lightRevision == revision, isIdle else { return }
                let catalogRevision = sceneCatalogRevision
                let snapshot = try await hueClient.snapshot(from: connection)
                guard !Task.isCancelled, connectionID == currentID, lightRevision == revision, isIdle else { return }
                if reloadCatalog {
                    apply(snapshot, catalogRevision: catalogRevision)
                } else {
                    lights = snapshot.lights
                    updateSiriCatalog(from: snapshot, at: connection)
                }
            } catch {
                return
            }
        }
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
        guard connectionID == id else { return }
        recallingSceneID = nil
        if sceneSyncPending { scheduleSceneSync() }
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

private struct RaySiriCatalog: Codable, Equatable {
    let certificateDigest: Data
    let scenes: [RaySiriSceneReference]
    let lights: [RaySiriLightReference]

    static func load(for connection: HueConnection) -> Self? {
        guard let location = url, let data = try? Data(contentsOf: location),
              let catalog = try? JSONDecoder().decode(Self.self, from: data),
              catalog.certificateDigest == connection.certificateDigest else { return nil }
        return catalog
    }

    func save() {
        guard let location = Self.url, let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: location, options: [.atomic, .completeFileProtection])
    }

    static func remove() {
        guard let location = url else { return }
        try? FileManager.default.removeItem(at: location)
    }

    private static var url: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ray-siri-catalog.json")
    }
}

enum OwnSceneArchive {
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

enum OwnSceneError: LocalizedError {
    case keychain
    case bridgeRequired
    case busy
    case sceneMissing
    case nameRequired
    case noTargets
    case invalidArchive
    case storage
    case unavailableTargets(missing: Int, unreachable: [String])
    case cannotDim([String])
    case activationFailed([String], total: Int)

    var errorDescription: String? {
        switch self {
        case .keychain:
            "Die Hue-Zugangsdaten konnten im iPhone-Schlüsselbund nicht geändert werden."
        case .bridgeRequired:
            "Verbinde ray mit deiner Hue Bridge."
        case .busy:
            "Warte, bis die aktuelle Hue-Aktion abgeschlossen ist."
        case .sceneMissing:
            "Diese Szene ist in ray nicht mehr gespeichert."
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
        }
    }
}
