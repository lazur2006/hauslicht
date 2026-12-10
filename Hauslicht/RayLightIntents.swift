import AppIntents
import Foundation

enum RaySiriNames {
    static let sceneShortcutLimit = 50
    static let lightShortcutLimit = 45

    private static let sceneNames = [
        ["Night", "Nacht"], ["Bedtime", "Schlafenszeit"], ["All off", "Alles aus"],
        ["Good Morning", "Guten Morgen"], ["Cook", "Kochen"], ["Dinnertime", "Abendessen"]
    ]

    private static let lightNames = [
        ["Desk lamp", "Desk light", "Schreibtischlampe", "Schreibtischlicht", "Schreibtisch Lampe"],
        ["Bedside lamp", "Bedside light", "Nachttischlampe", "Nachttischlicht"],
        ["Ceiling light", "Deckenlampe", "Deckenlicht"],
        ["Floor lamp", "Stehlampe", "Stehleuchte"],
        ["Reading lamp", "Reading light", "Leselampe", "Leseleuchte"],
        ["Wall light", "Wandlampe", "Wandleuchte"],
        ["Dining light", "Dining room light", "Esstischlampe", "Esszimmerlicht"],
        ["Range hood", "Extractor hood", "Abzugshaube", "Dunstabzugshaube"],
        ["Wardrobe light", "Closet light", "Kleiderschrank", "Schranklicht"]
    ]

    static func scene(_ name: String, group: String?) -> [String] {
        names(for: name, in: group, synonyms: sceneNames)
    }

    static func light(_ name: String, room: String?) -> [String] {
        names(for: name, in: room, synonyms: lightNames)
    }

    static func matches<Entity>(_ value: String, in entities: [Entity], names: KeyPath<Entity, [String]>) -> [Entity] {
        let query = key(value)
        guard !query.isEmpty else { return [] }
        return entities.filter { entity in entity[keyPath: names].contains { key($0) == query } }
    }

    private static func names(for name: String, in room: String?, synonyms: [[String]]) -> [String] {
        let nameKey = key(name)
        var names = [name]
        if let room, !room.isEmpty {
            names += ["\(name) in \(room)", "\(room) \(name)"]
        }
        if let alternatives = synonyms.first(where: { $0.contains { key($0) == nameKey } }) {
            names += alternatives
        }
        var seen = Set<String>()
        return names.filter { seen.insert(key($0)).inserted }
    }

    private static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

struct RayLampEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Light")
    static let defaultQuery = RayLampQuery()

    let id: String
    let name: String
    let roomName: String?
    let supportsDimming: Bool

    init(_ light: RaySiriLightReference) {
        id = light.id.lowercased()
        name = light.name
        roomName = light.roomName
        supportsDimming = light.supportsDimming
    }

    var names: [String] { RaySiriNames.light(name, room: roomName) }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: roomName.map { "\($0)" },
                              synonyms: names.dropFirst().map { "\($0)" })
    }
}

struct RayLampQuery: EntityStringQuery {
    fileprivate func lights() async throws -> [RayLampEntity] {
        try await LightStore.shared.siriLights().map(RayLampEntity.init)
    }

    func entities(for identifiers: [String]) async throws -> [RayLampEntity] {
        let byID = Dictionary(try await lights().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0] }
    }

    func entities(matching string: String) async throws -> [RayLampEntity] {
        let matches = RaySiriNames.matches(string, in: try await lights(), names: \.names)
        if !matches.isEmpty { return matches }
        for article in ["the ", "die ", "den ", "das "] where string.lowercased().hasPrefix(article) {
            return RaySiriNames.matches(String(string.dropFirst(article.count)), in: try await lights(), names: \.names)
        }
        return []
    }

    func suggestedEntities() async throws -> [RayLampEntity] {
        Array(try await lights().prefix(RaySiriNames.lightShortcutLimit))
    }
}

struct RayLightLevelEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Brightness Preset")
    static let defaultQuery = RayLightLevelQuery()

    let light: RayLampEntity
    let percent: Int

    var id: String { "\(light.id):\(percent)" }

    var displayRepresentation: DisplayRepresentation {
        let aliases: [LocalizedStringResource] = light.names.flatMap { name in
            ["\(name) \(percent)%", "\(name) \(percent) percent", "\(name) to \(percent) percent",
             "\(name) auf \(percent) Prozent", "die \(name) auf \(percent) Prozent"]
        }
        return DisplayRepresentation(title: "\(light.name) \(percent)%", subtitle: light.roomName.map { "\($0)" },
                                     synonyms: Array(aliases.dropFirst()))
    }
}

struct RayLightLevelQuery: EntityStringQuery {
    private static let commonLevels = [100, 0, 50, 25, 75, 10, 20, 30, 40, 60, 70, 80, 90]
    private static let levels = commonLevels + (0...100).filter { !commonLevels.contains($0) }

    func entities(for identifiers: [String]) async throws -> [RayLightLevelEntity] {
        let lights = try await RayLampQuery().lights()
        let byID = Dictionary(lights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { id in
            let parts = id.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let light = byID[String(parts[0])],
                  let percent = Int(parts[1]), (0...100).contains(percent), light.supportsDimming || percent == 0 else {
                return nil
            }
            return RayLightLevelEntity(light: light, percent: percent)
        }
    }

    func entities(matching string: String) async throws -> [RayLightLevelEntity] {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let suffix = text.range(of: #"\s+(?:(?:to|auf|at|bei)\s+)?[0-9]{1,3}\s*(?:%|percent|prozent)?$"#,
                                      options: [.regularExpression, .caseInsensitive]),
              let number = text[suffix].range(of: #"[0-9]{1,3}"#, options: .regularExpression),
              let percent = Int(text[number]), (0...100).contains(percent) else { return [] }

        let lamps = try await RayLampQuery().entities(matching: String(text[..<suffix.lowerBound]))
        return lamps.filter { $0.supportsDimming || percent == 0 }
            .map { RayLightLevelEntity(light: $0, percent: percent) }
    }

    func suggestedEntities() async throws -> [RayLightLevelEntity] {
        let lights = try await RayLampQuery().suggestedEntities()
        let scenes = try await LightStore.shared.siriScenes().prefix(RaySiriNames.sceneShortcutLimit)
        // Apple allows 1,000 effective trigger phrases per locale, counting entity substitutions.
        // Reserve ten templates per scene, five per light, and three per brightness preset.
        let limit = min(200, (980 - 10 * scenes.count - 5 * lights.count) / 3)
        return Array(Self.levels.lazy.flatMap { percent in
            lights.lazy.filter { $0.supportsDimming || percent == 0 }
                .map { RayLightLevelEntity(light: $0, percent: percent) }
        }.prefix(limit))
    }
}

struct TurnOnRayLightIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn On Light"
    static let description = IntentDescription("Turn on a light connected to your Hue Bridge.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @available(iOS 26.0, *) static let supportedModes: IntentModes = .background

    @Parameter(title: "Light", requestValueDialog: "Which light?") var light: RayLampEntity

    static var parameterSummary: some ParameterSummary { Summary("Turn on \(\.$light)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await runHueIntent { try await LightStore.shared.controlSiriLight(id: light.id, on: true) }
        return .result(dialog: "Turned on \(light.name).")
    }
}

struct TurnOffRayLightIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off Light"
    static let description = IntentDescription("Turn off a light connected to your Hue Bridge.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @available(iOS 26.0, *) static let supportedModes: IntentModes = .background

    @Parameter(title: "Light", requestValueDialog: "Which light?") var light: RayLampEntity

    static var parameterSummary: some ParameterSummary { Summary("Turn off \(\.$light)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await runHueIntent { try await LightStore.shared.controlSiriLight(id: light.id, on: false) }
        return .result(dialog: "Turned off \(light.name).")
    }
}

struct SetRayLightLevelIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Light Brightness"
    static let description = IntentDescription("Set a light to a brightness percentage.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @available(iOS 26.0, *) static let supportedModes: IntentModes = .background

    @Parameter(title: "Light and Brightness", requestValueDialog: "Which light and brightness?")
    var level: RayLightLevelEntity

    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$level)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = try await setBrightness(of: level.light, to: level.percent)
        return .result(dialog: dialog)
    }
}

struct AdjustRayLightBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Adjust Light Brightness"
    static let description = IntentDescription("Set a light to a brightness percentage.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @available(iOS 26.0, *) static let supportedModes: IntentModes = .background

    @Parameter(title: "Light", requestValueDialog: "Which light?") var light: RayLampEntity
    @Parameter(title: "Brightness", inclusiveRange: (0, 100), requestValueDialog: "What brightness percentage?")
    var percent: Int

    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$light) to \(\.$percent) percent") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = try await setBrightness(of: light, to: percent)
        return .result(dialog: dialog)
    }
}

private func setBrightness(of light: RayLampEntity, to percent: Int) async throws -> IntentDialog {
    try await runHueIntent { try await LightStore.shared.controlSiriLight(id: light.id, on: true, brightness: percent) }
    return "Set \(light.name) to \(percent) percent."
}
