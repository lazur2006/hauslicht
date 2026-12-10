import Combine
import Foundation
import Security

struct Light: Identifiable, Equatable {
    let id: String
    let name: String
    var isOn: Bool
    var brightnessPercent: Int?
    let isAvailable: Bool
    let supportsDimming: Bool
}

@MainActor
final class LightStore: ObservableObject {
    enum Mode: Hashable {
        case demo
        case connected
    }

    @Published private(set) var lights = LightStore.demoLights
    @Published private(set) var mode: Mode = .demo
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var pendingIDs: Set<Light.ID> = []

    private let client = HomeAssistantClient()
    private var connection: HomeAssistantConnection?
    private var connectionID = UUID()

    var connectionURL: String? { connection?.url.absoluteString }

    init() {
        if let saved = ConnectionKeychain.load() {
            connection = saved
            lights = []
            mode = .connected
        }
    }

    func clearError() {
        errorMessage = nil
    }

    func reload() async {
        guard let connection, !isLoading, pendingIDs.isEmpty else { return }
        let currentID = connectionID
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            let fetchedLights = try await client.lights(from: connection)
            guard connectionID == currentID, !Task.isCancelled else { return }
            lights = fetchedLights
        } catch {
            show(error, for: currentID)
        }
    }

    func connect(url: String, token: String) async -> Bool {
        guard !isLoading, pendingIDs.isEmpty else { return false }
        let currentID = connectionID
        isLoading = true
        clearError()
        defer { finishLoading(for: currentID) }

        do {
            let candidate = try HomeAssistantConnection(urlText: url, tokenText: token)
            let fetchedLights = try await client.lights(from: candidate)
            guard connectionID == currentID, !Task.isCancelled else { return false }
            try ConnectionKeychain.save(candidate)
            connection = candidate
            lights = fetchedLights
            mode = .connected
            return true
        } catch {
            show(error, for: currentID)
            return false
        }
    }

    func disconnect() {
        do {
            try ConnectionKeychain.delete()
            connectionID = UUID()
            connection = nil
            lights = Self.demoLights
            pendingIDs = []
            isLoading = false
            mode = .demo
            clearError()
        } catch {
            show(error, for: connectionID)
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
        guard !isLoading, !pendingIDs.contains(id),
              let index = lights.firstIndex(where: { $0.id == id }), lights[index].isAvailable,
              brightness == nil || lights[index].supportsDimming else { return }

        guard let connection else {
            lights[index].isOn = on
            if let brightness, on {
                lights[index].brightnessPercent = brightness
            }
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
            let updated = try await client.setLight(id: id, on: on, brightness: brightness, at: connection)
            guard connectionID == currentID, !Task.isCancelled else { return }
            if let currentIndex = lights.firstIndex(where: { $0.id == id }) {
                lights[currentIndex] = updated
            }
        } catch {
            show(error, for: currentID)
        }
    }

    private func finishLoading(for id: UUID) {
        if connectionID == id { isLoading = false }
    }

    private func show(_ error: Error, for id: UUID) {
        guard connectionID == id, !Task.isCancelled else { return }
        if let failure = error as? LightServiceError {
            errorMessage = failure.errorDescription
        } else if let network = error as? URLError {
            switch network.code {
            case .cancelled:
                return
            case .timedOut:
                errorMessage = "Home Assistant antwortet nicht. Prüfe die Adresse und das WLAN."
            case .appTransportSecurityRequiresSecureConnection:
                errorMessage = "iOS blockiert diese HTTP-Verbindung. Verwende eine lokale Adresse oder HTTPS."
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .secureConnectionFailed:
                errorMessage = "Die HTTPS-Verbindung konnte nicht geprüft werden. Prüfe das Serverzertifikat."
            default:
                errorMessage = "Home Assistant ist nicht erreichbar. Prüfe das WLAN und erlaube den Zugriff aufs lokale Netzwerk in den iPhone-Einstellungen."
            }
        } else {
            errorMessage = "Home Assistant hat eine unerwartete Antwort gesendet. Prüfe die Serveradresse."
        }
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
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Hauslicht",
         kSecAttrAccount as String: "home-assistant"]
    }

    static func load() -> HomeAssistantConnection? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let saved = try? JSONDecoder().decode(HomeAssistantConnection.self, from: data) else { return nil }
        return try? HomeAssistantConnection(urlText: saved.url.absoluteString, tokenText: saved.token)
    }

    static func save(_ connection: HomeAssistantConnection) throws {
        let data = try JSONEncoder().encode(connection)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { throw LightServiceError.keychain }
        } else if status != errSecSuccess {
            throw LightServiceError.keychain
        }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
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
