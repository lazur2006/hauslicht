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
}

@MainActor
final class LightStore: ObservableObject {
    enum Mode: String, Hashable {
        case demo
        case connected
        case hueBridge
    }

    @Published private(set) var lights = LightStore.demoLights
    @Published private(set) var scenes: [HueScene] = []
    @Published private(set) var devices: [HueDevice] = []
    @Published private(set) var homeScenes: [AppleHomeScene] = []
    @Published private(set) var appleHomeAccess: AppleHomeAccess = .notRequested
    @Published private(set) var mode: Mode = .demo
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var pendingIDs: Set<Light.ID> = []
    @Published private(set) var recallingSceneID: HueScene.ID?

    private let homeAssistantClient = HomeAssistantClient()
    private let hueClient = HueClient()
    private let appleHome = AppleHomeScenes()
    private var connection: Backend?
    private var connectionID = UUID()
    private static let preferredModeKey = "connection-mode"
    private static let appleHomeRequestedKey = "apple-home-requested"

    var connectionURL: String? {
        switch connection {
        case let .homeAssistant(saved): saved.url.absoluteString
        case let .hueBridge(saved): saved.host
        case nil: nil
        }
    }

    private var canFetch: Bool {
        !isLoading && pendingIDs.isEmpty && recallingSceneID == nil
    }

    init() {
        let preference = UserDefaults.standard.string(forKey: Self.preferredModeKey).flatMap(Mode.init(rawValue:))
        switch preference {
        case .hueBridge:
            if let saved = ConnectionKeychain.load(HueConnection.self, for: .hueBridge) {
                connection = .hueBridge(saved)
                mode = .hueBridge
            }
        case .connected, nil:
            if let saved = ConnectionKeychain.load(HomeAssistantConnection.self, for: .homeAssistant),
               let validated = try? HomeAssistantConnection(urlText: saved.url.absoluteString, tokenText: saved.token) {
                connection = .homeAssistant(validated)
                mode = .connected
            }
        case .demo:
            break
        }
        if connection != nil {
            lights = []
        }
        appleHome.onChange = { [weak self] access, scenes in
            self?.appleHomeAccess = access
            self?.homeScenes = scenes
        }
        if UserDefaults.standard.bool(forKey: Self.appleHomeRequestedKey) {
            appleHome.start()
        }
    }

    func clearError() {
        errorMessage = nil
    }

    func writeSceneTransfer() async -> String {
        struct Transfer: Encodable {
            let scenes: [TransferScene]
            let lights: [TransferLight]
        }
        guard case let .hueBridge(saved) = connection else { return "Hue-Verbindung fehlt." }
        let scenes = appleHome.transferScenes()
        guard !scenes.isEmpty else { return "Szenen werden noch geladen." }
        do {
            let lights = try await hueClient.transferLights(from: saved)
            let encoded = try JSONEncoder().encode(Transfer(scenes: scenes, lights: lights))
            let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
            try encoded.write(to: directory.appendingPathComponent("HueTransfer.json"), options: .atomic)
            return "\(scenes.count) Szenen und \(lights.count) Hue-Geräte für die Übernahme erfasst."
        } catch {
            return error.localizedDescription
        }
    }

    func reload() async {
        appleHome.refresh()
        guard let connection, canFetch else { return }
        let currentID = connectionID
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            switch connection {
            case let .homeAssistant(saved):
                let fetchedLights = try await homeAssistantClient.lights(from: saved)
                guard connectionID == currentID, !Task.isCancelled else { return }
                lights = fetchedLights
            case let .hueBridge(saved):
                let snapshot = try await hueClient.snapshot(from: saved)
                guard connectionID == currentID, !Task.isCancelled else { return }
                apply(snapshot)
            }
        } catch {
            show(error, for: currentID, backend: mode)
        }
    }

    func connectAppleHome() {
        UserDefaults.standard.set(true, forKey: Self.appleHomeRequestedKey)
        appleHome.start()
    }

    func connect(url: String, token: String) async -> Bool {
        guard canFetch else { return false }
        let currentID = connectionID
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            let candidate = try HomeAssistantConnection(urlText: url, tokenText: token)
            let fetchedLights = try await homeAssistantClient.lights(from: candidate)
            guard connectionID == currentID, !Task.isCancelled else { return false }
            try ConnectionKeychain.save(candidate, for: .homeAssistant)
            connection = .homeAssistant(candidate)
            lights = fetchedLights
            scenes = []
            devices = []
            setMode(.connected)
            return true
        } catch {
            show(error, for: currentID, backend: .connected)
            return false
        }
    }

    func connectToHue(host: String) async -> Bool {
        guard canFetch else { return false }
        let currentID = connectionID
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            let candidate = try await hueClient.pair(host: host)
            let snapshot = try await hueClient.snapshot(from: candidate)
            guard connectionID == currentID, !Task.isCancelled else { return false }
            try ConnectionKeychain.save(candidate, for: .hueBridge)
            connection = .hueBridge(candidate)
            apply(snapshot)
            setMode(.hueBridge)
            return true
        } catch {
            show(error, for: currentID, backend: .hueBridge)
            return false
        }
    }

    func disconnect() {
        guard let connection else { return }
        do {
            switch connection {
            case .homeAssistant: try ConnectionKeychain.delete(.homeAssistant)
            case .hueBridge: try ConnectionKeychain.delete(.hueBridge)
            }
            connectionID = UUID()
            self.connection = nil
            lights = Self.demoLights
            scenes = []
            devices = []
            pendingIDs = []
            recallingSceneID = nil
            isLoading = false
            setMode(.demo)
            clearError()
        } catch {
            show(error, for: connectionID, backend: mode)
        }
    }

    func recall(_ scene: HueScene) async {
        guard case let .hueBridge(saved) = connection, canFetch,
              scenes.contains(where: { $0.id == scene.id }) else { return }
        let currentID = connectionID
        recallingSceneID = scene.id
        clearError()
        defer {
            if connectionID == currentID { recallingSceneID = nil }
        }

        do {
            try await hueClient.recallScene(id: scene.id, isSmart: scene.isSmart, at: saved)
            let snapshot = try await hueClient.snapshot(from: saved)
            guard connectionID == currentID, !Task.isCancelled else { return }
            apply(snapshot)
        } catch {
            show(error, for: currentID, backend: .hueBridge)
        }
    }

    func recall(_ scene: AppleHomeScene) async {
        guard canFetch, appleHomeAccess == .authorized,
              homeScenes.contains(where: { $0.id == scene.id }) else { return }
        let currentID = connectionID
        recallingSceneID = scene.id
        clearError()
        defer {
            if connectionID == currentID && recallingSceneID == scene.id { recallingSceneID = nil }
        }

        do {
            try await appleHome.recall(scene.id)
            guard connectionID == currentID, !Task.isCancelled else { return }
            recallingSceneID = nil
            await reload()
        } catch {
            guard connectionID == currentID, !Task.isCancelled else { return }
            errorMessage = "Apple Home konnte die Szene nicht ausführen. \(error.localizedDescription)"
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
            switch connection {
            case let .homeAssistant(saved):
                let updated = try await homeAssistantClient.setLight(id: id, on: on, brightness: brightness, at: saved)
                guard connectionID == currentID, !Task.isCancelled,
                      let currentIndex = lights.firstIndex(where: { $0.id == id }) else { return }
                lights[currentIndex] = updated
            case let .hueBridge(saved):
                try await hueClient.setLight(id: id, on: on, brightness: brightness, at: saved)
                guard connectionID == currentID, !Task.isCancelled,
                      let currentIndex = lights.firstIndex(where: { $0.id == id }) else { return }
                applyPower(at: currentIndex, on: on, brightness: brightness)
            }
        } catch {
            show(error, for: currentID, backend: mode)
        }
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
        }
    }

    private func setMode(_ mode: Mode) {
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.preferredModeKey)
    }

    private func finishLoading(for id: UUID) {
        if connectionID == id { isLoading = false }
    }

    private func show(_ error: Error, for id: UUID, backend: Mode) {
        guard connectionID == id, !Task.isCancelled else { return }
        let server = backend == .hueBridge ? "Die Hue Bridge" : "Home Assistant"
        if let network = error as? URLError {
            switch network.code {
            case .cancelled:
                return
            case .timedOut:
                errorMessage = "\(server) antwortet nicht. Prüfe die Adresse und das WLAN."
            case .appTransportSecurityRequiresSecureConnection:
                errorMessage = "iOS blockiert diese HTTP-Verbindung. Verwende eine lokale Adresse oder HTTPS."
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .secureConnectionFailed:
                errorMessage = "Die HTTPS-Verbindung konnte nicht geprüft werden. Prüfe das Serverzertifikat."
            default:
                errorMessage = "\(server) ist nicht erreichbar. Prüfe das WLAN und erlaube den Zugriff aufs lokale Netzwerk in den iPhone-Einstellungen."
            }
        } else if let message = (error as? LocalizedError)?.errorDescription {
            errorMessage = message
        } else {
            errorMessage = "\(server) hat eine unerwartete Antwort gesendet. Prüfe die Serveradresse."
        }
    }

    private enum Backend {
        case homeAssistant(HomeAssistantConnection)
        case hueBridge(HueConnection)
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

private struct HomeAssistantConnection: Codable, Sendable {
    let url: URL
    let token: String

    init(urlText: String, tokenText: String) throws {
        let input = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: input),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let url = parts.url else {
            throw LightServiceError.invalidAddress
        }
        if scheme == "http", !Self.isLocalHTTPHost(host) {
            throw LightServiceError.insecureAddress
        }
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw LightServiceError.invalidToken
        }
        self.url = url
        self.token = token
    }

    private static func isLocalHTTPHost(_ host: String) -> Bool {
        let name = host.lowercased()
        if ["127.0.0.1", "::1", "[::1]"].contains(name) { return true }
        if name.hasSuffix(".local") { return true }
        if !name.contains("."), let first = name.utf8.first, (97...122).contains(first) {
            return name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }

        let octets = name.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        let numbers = octets.compactMap { octet -> UInt8? in
            guard let value = UInt8(octet), String(value) == octet else { return nil }
            return value
        }
        guard numbers.count == 4 else { return false }
        return numbers[0] == 10
            || (numbers[0] == 172 && (16...31).contains(numbers[1]))
            || (numbers[0] == 192 && numbers[1] == 168)
    }
}

private struct HomeAssistantClient: Sendable {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func lights(from connection: HomeAssistantConnection) async throws -> [Light] {
        let data = try await request(["api", "states"], at: connection)
        let states = try JSONDecoder().decode([EntityState].self, from: data)
        return states.filter { $0.id.hasPrefix("light.") }
            .map(\.light)
            .sorted { lhs, rhs in
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
            }
    }

    func setLight(id: String, on: Bool, brightness: Int?, at connection: HomeAssistantConnection) async throws -> Light {
        let action = on ? "turn_on" : "turn_off"
        let body = try JSONEncoder().encode(LightAction(id: id, brightness: on ? brightness : nil))
        let response = try await request(["api", "services", "light", action], at: connection, body: body)
        let changed = try JSONDecoder().decode([EntityState].self, from: response)
        if let state = changed.last(where: { $0.id == id }) { return state.light }

        let data = try await request(["api", "states", id], at: connection)
        let state = try JSONDecoder().decode(EntityState.self, from: data)
        guard state.id == id else { throw LightServiceError.invalidResponse }
        return state.light
    }

    private func request(_ path: [String], at connection: HomeAssistantConnection, body: Data? = nil) async throws -> Data {
        let url = path.reduce(connection.url) { $0.appendingPathComponent($1) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw LightServiceError.invalidResponse }
        switch response.statusCode {
        case 200...299: return data
        case 300...399: throw LightServiceError.redirect
        case 401, 403: throw LightServiceError.unauthorized
        default: throw LightServiceError.httpStatus(response.statusCode)
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct LightAction: Encodable {
        let id: String
        let brightness: Int?

        enum CodingKeys: String, CodingKey {
            case id = "entity_id"
            case brightness = "brightness_pct"
        }
    }

    private struct EntityState: Decodable {
        let id: String
        let state: String
        let attributes: Attributes?

        enum CodingKeys: String, CodingKey {
            case id = "entity_id"
            case state, attributes
        }

        var light: Light {
            let name = attributes?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = id.dropFirst("light.".count).replacingOccurrences(of: "_", with: " ")
            let level = attributes?.brightness.map { Int((Double(min(255, max(0, $0))) / 255 * 100).rounded()) }
            let dimmable = level != nil || attributes?.colorModes?.contains { $0 != "onoff" && $0 != "unknown" } == true
            return Light(id: id, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback, isOn: state == "on",
                         brightnessPercent: level, isAvailable: state == "on" || state == "off", supportsDimming: dimmable)
        }

        struct Attributes: Decodable {
            let name: String?
            let brightness: Int?
            let colorModes: [String]?

            enum CodingKeys: String, CodingKey {
                case name = "friendly_name"
                case brightness
                case colorModes = "supported_color_modes"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                name = try? container.decode(String.self, forKey: .name)
                brightness = try? container.decode(Int.self, forKey: .brightness)
                colorModes = try? container.decode([String].self, forKey: .colorModes)
            }
        }
    }
}

private enum ConnectionKeychain {
    enum Account: String {
        case homeAssistant = "home-assistant"
        case hueBridge = "hue-bridge"
    }

    private static func query(for account: Account) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Hauslicht",
         kSecAttrAccount as String: account.rawValue]
    }

    static func load<Connection: Decodable>(_ type: Connection.Type, for account: Account) -> Connection? {
        var lookup = query(for: account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<Connection: Encodable>(_ connection: Connection, for account: Account) throws {
        let data = try JSONEncoder().encode(connection)
        let update = [kSecValueData as String: data]
        let lookup = query(for: account)
        let status = SecItemUpdate(lookup as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = lookup
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { throw LightServiceError.keychain }
        } else if status != errSecSuccess {
            throw LightServiceError.keychain
        }
    }

    static func delete(_ account: Account) throws {
        let status = SecItemDelete(query(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LightServiceError.keychain }
    }
}

private enum LightServiceError: LocalizedError {
    case invalidAddress, insecureAddress, invalidToken, unauthorized, redirect, invalidResponse, keychain
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "Gib die vollständige Home-Assistant-Adresse ein, zum Beispiel http://homeassistant.local:8123."
        case .insecureAddress: return "Für eine Adresse außerhalb des Heimnetzes ist HTTPS erforderlich."
        case .invalidToken: return "Gib ein gültiges langlebiges Home-Assistant-Zugriffstoken ein."
        case .unauthorized: return "Home Assistant verweigert den Zugriff. Prüfe dein Zugriffstoken und die Benutzerrechte."
        case .redirect: return "Der Server leitet die Anfrage um. Gib die endgültige Home-Assistant-Adresse ein."
        case .invalidResponse: return "Der Server hat keine gültige Home-Assistant-Antwort gesendet."
        case .keychain: return "Die Zugangsdaten konnten im iPhone-Schlüsselbund nicht geändert werden."
        case let .httpStatus(code): return "Home Assistant meldet HTTP \(code). Prüfe die Serveradresse und versuche es erneut."
        }
    }
}
