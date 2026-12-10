import AppIntents
import Foundation
import OSLog

struct RaySceneEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Scene")
    static let defaultQuery = RaySceneQuery()

    let id: UUID
    let name: String

    init(_ scene: OwnScene) {
        id = scene.id
        name = scene.name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct RaySceneQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [RaySceneEntity] {
        let scenes = try OwnSceneArchive.load()
        let byID = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0].map(RaySceneEntity.init) }
    }

    func entities(matching string: String) async throws -> [RaySceneEntity] {
        let name = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        return try OwnSceneArchive.load().filter { scene in
            scene.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                               locale: .current) == .orderedSame
        }.map(RaySceneEntity.init)
    }

    func suggestedEntities() async throws -> [RaySceneEntity] {
        try OwnSceneArchive.load().map(RaySceneEntity.init)
    }
}

struct StartRaySceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Scene"
    static let description = IntentDescription("Start a saved scene on your Hue Bridge.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Scene", requestValueDialog: "Which scene should I start?")
    var scene: RaySceneEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Start \(\.$scene)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await runHueIntent {
            try await LightStore.shared.activateOwnScene(id: scene.id)
        }
        return .result(dialog: "Started \(scene.name).")
    }
}

struct TurnOffRayLightsIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off All Lights"
    static let description = IntentDescription("Turn off all lights connected to your Hue Bridge.")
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

private func runHueIntent(_ action: () async throws -> Void) async throws {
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
                "Start a scene with \(.applicationName)"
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
    }
}

private enum RaySceneIntentError: Error, CustomLocalizedStringResourceConvertible {
    case sceneMissing, bridgeRequired, busy, unreachable, unavailableLights, failed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .sceneMissing: "This scene is no longer saved in ray."
        case .bridgeRequired: "Open ray and connect your Hue Bridge."
        case .busy: "Another Hue action is in progress. Try again in a moment."
        case .unreachable: "I couldn't reach the Hue Bridge. Check your Wi-Fi connection."
        case .unavailableLights: "The scene didn't reach all of its lights."
        case .failed: "I couldn't send the command. Check the connection in ray."
        }
    }
}
