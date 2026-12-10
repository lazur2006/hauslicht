import Foundation
@preconcurrency import HomeKit

struct TransferScene: Encodable {
    let id: String
    let name: String
    let targets: [TransferCharacteristic]
    let unsupportedActions: Int
}

struct TransferCharacteristic: Encodable {
    let accessoryID: String
    let serviceID: String
    let name: String
    let room: String?
    let model: String?
    let serial: String?
    let kind: String
    let value: Double
    let current: Double?
}

enum AppleHomeAccess: Equatable {
    case notRequested
    case loading
    case authorized
    case denied
}

struct AppleHomeScene: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let roomNames: [String]
    let homeName: String?
    let settings: [AppleHomeSceneSetting]
    let actionCount: Int

    var groupName: String? { roomNames.count == 1 ? roomNames.first : nil }
}

struct AppleHomeSceneSetting: Identifiable, Equatable, Sendable {
    let id: String
    let accessoryID: String
    let accessoryName: String
    let roomName: String?
    let title: String
    let value: String
}

@MainActor
final class AppleHomeScenes: NSObject, HMHomeManagerDelegate, HMHomeDelegate {
    var onChange: ((AppleHomeAccess, [AppleHomeScene]) -> Void)?

    private var manager: HMHomeManager?
    private var didLoadHomes = false
    private var actionSets: [AppleHomeScene.ID: (home: HMHome, actionSet: HMActionSet)] = [:]

    func start() {
        if manager == nil {
            let manager = HMHomeManager()
            self.manager = manager
            manager.delegate = self
        }
        refresh()
    }

    func refresh() {
        guard let manager else { return }
        let status = manager.authorizationStatus
        if status.contains(.restricted) || (status.contains(.determined) && !status.contains(.authorized)) {
            actionSets = [:]
            onChange?(.denied, [])
            return
        }
        guard didLoadHomes, status.contains(.authorized) else {
            actionSets = [:]
            onChange?(.loading, [])
            return
        }

        let homes = manager.homes.map { home in
            (home: home, scenes: home.actionSets.filter(Self.isScene))
        }
        let homesWithScenes = homes.filter { !$0.scenes.isEmpty }.count
        var records: [AppleHomeScene.ID: (home: HMHome, actionSet: HMActionSet)] = [:]
        var scenes: [AppleHomeScene] = []
        for (home, actionSets) in homes {
            home.delegate = self
            for actionSet in actionSets {
                let id = "apple-home:\(home.uniqueIdentifier.uuidString):\(actionSet.uniqueIdentifier.uuidString)"
                let settings = actionSet.actions.compactMap(Self.setting(for:)).sorted(by: Self.settingPrecedes)
                let rooms = Set(settings.compactMap(\.roomName)).sorted(by: Self.namePrecedes)
                records[id] = (home, actionSet)
                scenes.append(AppleHomeScene(
                    id: id,
                    name: actionSet.name,
                    roomNames: rooms,
                    homeName: homesWithScenes > 1 ? home.name : nil,
                    settings: settings,
                    actionCount: actionSet.actions.count
                ))
            }
        }
        actionSets = records
        let orderedScenes = scenes.sorted { first, second in
            let comparison = first.name.localizedStandardCompare(second.name)
            return comparison == .orderedSame ? first.id < second.id : comparison == .orderedAscending
        }
        onChange?(.authorized, orderedScenes)
    }

    func recall(_ id: AppleHomeScene.ID) async throws {
        guard manager?.authorizationStatus.contains(.authorized) == true else {
            throw SceneError.accessDenied
        }
        guard let scene = actionSets[id] else { throw SceneError.unavailable }
        try await scene.home.executeActionSet(scene.actionSet)
    }

    func transferScenes() -> [TransferScene] {
        actionSets.map { id, record in
            let targets = record.actionSet.actions.compactMap { action -> TransferCharacteristic? in
                guard let write = action as? HMCharacteristicWriteAction<NSNumber>,
                      let service = write.characteristic.service, let accessory = service.accessory,
                      let target = (write.targetValue as AnyObject) as? NSNumber
                else { return nil }
                let kind: String
                switch write.characteristic.characteristicType {
                case HMCharacteristicTypePowerState: kind = "on"
                case HMCharacteristicTypeBrightness: kind = "brightness"
                case HMCharacteristicTypeHue: kind = "hue"
                case HMCharacteristicTypeSaturation: kind = "saturation"
                case HMCharacteristicTypeColorTemperature: kind = "mirek"
                default: kind = write.characteristic.characteristicType
                }
                let info = accessory.services.flatMap(\.characteristics)
                let serial = info.first(where: { $0.characteristicType == HMCharacteristicTypeSerialNumber })?.value as? String
                let model = info.first(where: { $0.characteristicType == HMCharacteristicTypeModel })?.value as? String
                return TransferCharacteristic(
                    accessoryID: accessory.uniqueIdentifier.uuidString, serviceID: service.uniqueIdentifier.uuidString,
                    name: accessory.name, room: accessory.room?.name, model: model ?? accessory.model,
                    serial: serial, kind: kind, value: target.doubleValue,
                    current: (write.characteristic.value as? NSNumber)?.doubleValue
                )
            }
            return TransferScene(id: id, name: record.actionSet.name, targets: targets,
                                 unsupportedActions: record.actionSet.actions.count - targets.count)
        }.sorted { $0.name < $1.name }
    }

    private static func isScene(_ actionSet: HMActionSet) -> Bool {
        !actionSet.actions.isEmpty && actionSet.actionSetType != HMActionSetTypeTriggerOwned
    }

    private static func setting(for action: HMAction) -> AppleHomeSceneSetting? {
        // Objective-C lightweight generics use the same runtime class for every target value.
        guard let write = action as? HMCharacteristicWriteAction<NSNumber> else { return nil }
        let characteristic = write.characteristic
        let target: AnyObject = write.targetValue
        let service = characteristic.service
        let accessory = service?.accessory
        let details = describe(characteristic, target: target)
        return AppleHomeSceneSetting(
            id: action.uniqueIdentifier.uuidString,
            accessoryID: accessory?.uniqueIdentifier.uuidString ?? service?.uniqueIdentifier.uuidString
                ?? action.uniqueIdentifier.uuidString,
            accessoryName: accessory?.name ?? service?.name ?? "Gerät",
            roomName: accessory?.room?.name,
            title: details.title,
            value: details.value
        )
    }

    private static func describe(_ characteristic: HMCharacteristic, target: AnyObject) -> (title: String, value: String) {
        guard let number = target as? NSNumber else {
            return (characteristic.localizedDescription, (target as? String) ?? "HomeKit-Wert")
        }
        switch characteristic.characteristicType {
        case HMCharacteristicTypePowerState:
            return ("Schaltzustand", number.boolValue ? "Ein" : "Aus")
        case HMCharacteristicTypeBrightness:
            return ("Helligkeit", "\(number.stringValue) %")
        case HMCharacteristicTypeHue:
            return ("Farbton", "\(number.stringValue)°")
        case HMCharacteristicTypeSaturation:
            return ("Sättigung", "\(number.stringValue) %")
        case HMCharacteristicTypeColorTemperature:
            return ("Farbtemperatur", "\(number.stringValue) Mired")
        default:
            return (characteristic.localizedDescription, number.stringValue)
        }
    }

    private static func settingPrecedes(_ first: AppleHomeSceneSetting, _ second: AppleHomeSceneSetting) -> Bool {
        for (lhs, rhs) in [(first.roomName ?? "", second.roomName ?? ""), (first.accessoryName, second.accessoryName),
                           (first.title, second.title)] {
            let comparison = lhs.localizedStandardCompare(rhs)
            if comparison != .orderedSame { return comparison == .orderedAscending }
        }
        return first.id < second.id
    }

    private static func namePrecedes(_ first: String, _ second: String) -> Bool {
        first.localizedStandardCompare(second) == .orderedAscending
    }

    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor [weak self] in
            self?.didLoadHomes = true
            self?.refresh()
        }
    }

    nonisolated func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        scheduleRefresh()
    }

    nonisolated func homeManager(_ manager: HMHomeManager, didAdd home: HMHome) {
        scheduleRefresh()
    }

    nonisolated func homeManager(_ manager: HMHomeManager, didRemove home: HMHome) {
        scheduleRefresh()
    }

    nonisolated func home(_ home: HMHome, didAdd actionSet: HMActionSet) {
        scheduleRefresh()
    }

    nonisolated func home(_ home: HMHome, didRemove actionSet: HMActionSet) {
        scheduleRefresh()
    }

    nonisolated func home(_ home: HMHome, didUpdateActionsFor actionSet: HMActionSet) {
        scheduleRefresh()
    }

    nonisolated func home(_ home: HMHome, didUpdateNameFor actionSet: HMActionSet) {
        scheduleRefresh()
    }

    private nonisolated func scheduleRefresh() {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    private enum SceneError: LocalizedError {
        case accessDenied
        case unavailable

        var errorDescription: String? {
            switch self {
            case .accessDenied: "Erlaube Hauslicht in den iPhone-Einstellungen den Zugriff auf Apple Home."
            case .unavailable: "Diese Szene ist in Apple Home nicht mehr verfügbar."
            }
        }
    }
}
