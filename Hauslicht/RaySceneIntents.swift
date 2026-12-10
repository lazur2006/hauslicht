import AppIntents
import Foundation
import OSLog

struct RaySceneEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Scene")
    static let defaultQuery = RaySceneQuery()

    let id: UUID
#if RAY_SIRI_AI_PREVIEW
    @Property(title: "Scene Name", description: "The saved name of the lighting scene in ray.")
#endif
    var name: String
    let referenceID: String
#if RAY_SIRI_AI_PREVIEW
    @Property(title: "Room", description: "The Hue room or zone used to distinguish similarly named items.")
#endif
    var groupName: String?

    init?(_ scene: RaySiriSceneReference) {
        guard let suffix = scene.id.split(separator: ":").last,
              let id = UUID(uuidString: String(suffix)) else { return nil }
        self.id = id
        name = scene.name
        referenceID = scene.id
        groupName = scene.groupName
    }

    var names: [String] { RaySiriNames.scene(name, group: groupName) }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: groupName.map { "\($0)" },
                              synonyms: names.dropFirst().map { "\($0)" })
    }
}

struct RaySceneQuery: EntityStringQuery, EnumerableEntityQuery {
    func allEntities() async throws -> [RaySceneEntity] {
        try await LightStore.shared.siriScenes().compactMap(RaySceneEntity.init)
    }

    func entities(for identifiers: [UUID]) async throws -> [RaySceneEntity] {
        let scenes = try await allEntities()
        let byID = Dictionary(scenes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0] }
    }

    func entities(matching string: String) async throws -> [RaySceneEntity] {
        let scenes = try await allEntities()
        return RaySiriNames.matches(string, in: scenes, names: \.names)
    }

    func suggestedEntities() async throws -> [RaySceneEntity] {
        Array(try await allEntities().prefix(RaySiriNames.sceneShortcutLimit))
    }
}

#if RAY_SIRI_AI_PREVIEW
@AppIntent(.tool)
#endif
struct StartRaySceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Scene"
    static let description = IntentDescription(
        "Activate a saved ray or Philips Hue scene by name, optionally qualified by its room. Use this for requests such as starting, running, setting, or switching to a scene."
    )
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Scene", description: "The name of a saved lighting scene. Use its room if more than one has the same name.",
               requestValueDialog: "Which scene should I start?")
    var scene: RaySceneEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Start \(\.$scene)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await runHueIntent {
            try await LightStore.shared.activateSiriScene(id: scene.referenceID)
        }
        return .result(dialog: "Started \(scene.name).")
    }
}

#if RAY_SIRI_AI_PREVIEW
@AppIntent(.tool)
#endif
struct TurnOffRayLightsIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off All Lights"
    static let description = IntentDescription("Switch off every light connected to the Philips Hue Bridge paired with ray.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await runHueIntent {
            try await LightStore.shared.turnOffAllLights()
        }
        return .result(dialog: "Hue accepted the all-off command.")
    }
}

func runHueIntent(_ action: () async throws -> Void) async throws {
    do {
        try await action()
    } catch OwnSceneError.sceneMissing {
        throw RaySceneIntentError.sceneMissing
    } catch OwnSceneError.bridgeRequired, HueError.authorization, HueError.certificateMismatch {
        throw RaySceneIntentError.bridgeRequired
    } catch OwnSceneError.busy {
        throw RaySceneIntentError.busy
    } catch HueError.unreachable {
        throw RaySceneIntentError.unreachable
    } catch OwnSceneError.unavailableTargets(_, _), OwnSceneError.activationFailed(_, _) {
        throw RaySceneIntentError.unavailableLights
    } catch RaySiriLightError.lightMissing {
        throw RaySceneIntentError.lightMissing
    } catch RaySiriLightError.lightUnavailable {
        throw RaySceneIntentError.lightUnavailable
    } catch RaySiriLightError.dimmingUnsupported {
        throw RaySceneIntentError.dimmingUnsupported
    } catch RaySiriLightError.invalidBrightness {
        throw RaySceneIntentError.invalidBrightness
    } catch is CancellationError {
        throw CancellationError()
    } catch {
        throw RaySceneIntentError.failed
    }

    Logger(subsystem: "afterglow.ray", category: "Siri").notice("Ray Siri action acknowledged by Hue")
}

struct RayAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRaySceneIntent(),
            phrases: [
                "Set the \(\.$scene) lighting scene in \(.applicationName)",
                "Choose a lighting scene in \(.applicationName)",
                "Activate \(\.$scene) using \(.applicationName)",
                "Activate \(\.$scene) with \(.applicationName)",
                "\(\.$scene) in \(.applicationName)",
                "Start \(\.$scene) with \(.applicationName)",
                "Start a scene with \(.applicationName)",
                "Start \(\.$scene) using \(.applicationName)",
                "Run \(\.$scene) using \(.applicationName)",
                "Set \(\.$scene) using \(.applicationName)",
                "Switch to \(\.$scene) using \(.applicationName)",
                "Turn on \(\.$scene) using \(.applicationName)"
            ],
            shortTitle: "Start Scene",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: TurnOffRayLightsIntent(),
            phrases: [
                "Turn off all lights using \(.applicationName)",
                "Turn off all lights with \(.applicationName)",
                "Turn off all lights in \(.applicationName)"
            ],
            shortTitle: "Turn Off All Lights",
            systemImageName: "lightbulb.slash"
        )
        AppShortcut(
            intent: TurnOnRayLightIntent(),
            phrases: [
                "Turn \(\.$light) on using \(.applicationName)",
                "Switch on \(\.$light) using \(.applicationName)",
                "Switch a light on using \(.applicationName)"
            ],
            shortTitle: "Turn On Light",
            systemImageName: "lightbulb"
        )
        AppShortcut(
            intent: TurnOffRayLightIntent(),
            phrases: [
                "Turn \(\.$light) off using \(.applicationName)",
                "Switch off \(\.$light) using \(.applicationName)",
                "Switch a light off using \(.applicationName)"
            ],
            shortTitle: "Turn Off Light",
            systemImageName: "lightbulb.slash"
        )
        AppShortcut(
            intent: SetRayLightLevelIntent(),
            phrases: [
                "Turn \(\.$level) using \(.applicationName)",
                "Set \(\.$level) using \(.applicationName)",
                "Dim \(\.$level) using \(.applicationName)"
            ],
            shortTitle: "Set Light Brightness",
            systemImageName: "light.max"
        )
        AppShortcut(
            intent: AdjustRayLightBrightnessIntent(),
            phrases: [
                "Set the brightness of \(\.$light) using \(.applicationName)",
                "Set a light's brightness using \(.applicationName)"
            ],
            shortTitle: "Adjust Light Brightness",
            systemImageName: "slider.horizontal.3"
        )
    }
}

private enum RaySceneIntentError: Error, CustomLocalizedStringResourceConvertible {
    case sceneMissing, bridgeRequired, busy, unreachable, unavailableLights, failed
    case lightMissing, lightUnavailable, dimmingUnsupported, invalidBrightness

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .sceneMissing: "This scene is no longer saved in ray."
        case .bridgeRequired: "Open ray and connect your Hue Bridge."
        case .busy: "Another Hue action is in progress. Try again in a moment."
        case .unreachable: "I couldn't reach the Hue Bridge. Check your Wi-Fi connection."
        case .unavailableLights: "The scene didn't reach all of its lights."
        case .failed: "I couldn't send the command. Check the connection in ray."
        case .lightMissing: "This light is no longer available in ray."
        case .lightUnavailable: "This light is offline."
        case .dimmingUnsupported: "This light cannot be dimmed."
        case .invalidBrightness: "Use a whole number from 0 to 100."
        }
    }
}
