import CryptoKit
import Foundation
import Security

struct HueConnection: Codable, Sendable {
    let host: String
    let applicationKey: String
    let certificateDigest: Data
}

struct HueScene: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let groupName: String?
    let isSmart: Bool
}

struct HueDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: String?
    let kind: String?
}

struct HueSnapshot: Sendable {
    let lights: [Light]
    let scenes: [HueScene]
    let devices: [HueDevice]
}

struct TransferLight: Codable {
    let id: String
    let name: String
    let room: String?
    let legacyID: String?
    let hardwareID: String?
    let bridgeDeviceID: String?
    let model: String?
    let gamut: Gamut?
    let currentOn: Bool?
    let currentBrightness: Double?
    let currentMirek: Int?

    struct Gamut: Codable {
        let red: Point
        let green: Point
        let blue: Point
    }

    struct Point: Codable {
        let x: Double
        let y: Double
    }
}

struct HueClient: Sendable {
    func pair(host input: String) async throws -> HueConnection {
        let host = try Self.localHost(from: input)
        let body = try JSONEncoder().encode(PairRequest(devicetype: "hauslicht#iphone"))
        let (data, certificateDigest) = try await request(.post, host: host, path: ["api"], body: body)
        let response = try JSONDecoder().decode([PairResponse].self, from: data)

        if response.contains(where: { $0.error?.type == 101 }) {
            throw HueError.linkButtonRequired
        }
        guard let key = response.compactMap(\.success?.username).first, Self.isValidKey(key) else {
            throw HueError.pairingRejected
        }
        guard let certificateDigest else {
            throw HueError.certificateMismatch
        }
        return HueConnection(host: host, applicationKey: key, certificateDigest: certificateDigest)
    }

    func snapshot(from connection: HueConnection) async throws -> HueSnapshot {
        let resources: [Resource] = try await clip(.get, at: connection)
        return Self.snapshot(from: resources)
    }

    func transferLights(from connection: HueConnection) async throws -> [TransferLight] {
        let resources: [Resource] = try await clip(.get, at: connection)
        let byID = Dictionary(resources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lightDetails = Dictionary(Self.snapshot(from: resources).lights.map { ($0.id, $0) },
                                      uniquingKeysWith: { first, _ in first })
        let connectivity = Dictionary(resources.compactMap { resource -> (String, String)? in
            guard let owner = resource.owner?.rid, let mac = resource.macAddress else { return nil }
            return (owner, mac)
        }, uniquingKeysWith: { first, _ in first })
        return resources.compactMap { resource in
            guard resource.type == "light", let light = lightDetails[resource.id] else { return nil }
            let model = resource.owner.flatMap { byID[$0.rid]?.productData?.modelID }
            return TransferLight(id: light.id, name: light.name, room: light.roomName, legacyID: resource.legacyID,
                                 hardwareID: resource.owner.flatMap { connectivity[$0.rid] },
                                 bridgeDeviceID: resource.owner?.rid, model: model, gamut: resource.color?.gamut,
                                 currentOn: resource.on?.on, currentBrightness: resource.dimming?.brightness,
                                 currentMirek: resource.transferTemperature?.mirek)
        }
    }

    func setLight(id: String, on: Bool, brightness: Int?, at connection: HueConnection) async throws {
        guard UUID(uuidString: id) != nil else { throw HueError.invalidResource }
        let dimming = brightness.flatMap { value in
            on && value > 0 ? LightAction.Dimming(brightness: min(value, 100)) : nil
        }
        let action = LightAction(on: .init(on: on), dimming: dimming)
        let _: [ResourceReference] = try await clip(
            .put, at: connection, path: ["light", id], body: try JSONEncoder().encode(action)
        )
    }

    func recallScene(id: String, isSmart: Bool = false, at connection: HueConnection) async throws {
        guard UUID(uuidString: id) != nil else { throw HueError.invalidResource }
        let action = SceneAction(recall: .init(action: isSmart ? "activate" : "active"))
        let _: [ResourceReference] = try await clip(
            .put, at: connection, path: [isSmart ? "smart_scene" : "scene", id],
            body: try JSONEncoder().encode(action)
        )
    }

    private func clip<Value: Decodable>(
        _ method: Method, at connection: HueConnection, path: [String] = [], body: Data? = nil
    ) async throws -> [Value] {
        let host = try Self.localHost(from: connection.host)
        guard Self.isValidKey(connection.applicationKey) else { throw HueError.authorization }
        guard connection.certificateDigest.count == 32 else { throw HueError.certificateMismatch }

        let (data, _) = try await request(
            method, host: host, path: ["clip", "v2", "resource"] + path,
            body: body, key: connection.applicationKey, certificateDigest: connection.certificateDigest
        )
        let response = try JSONDecoder().decode(CLIPResponse<Value>.self, from: data)
        guard response.errors.isEmpty else { throw HueError.requestRejected }
        guard let values = response.data else { throw HueError.invalidResponse }
        return values
    }

    private func request(
        _ method: Method, host: String, path: [String], body: Data? = nil,
        key: String? = nil, certificateDigest: Data? = nil
    ) async throws -> (Data, Data?) {
        var address = URLComponents()
        address.scheme = "https"
        address.host = host
        address.path = "/" + path.joined(separator: "/")
        guard let url = address.url else { throw HueError.invalidAddress }

        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key {
            request.setValue(key, forHTTPHeaderField: "hue-application-key")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let delegate = BridgeDelegate(host: host, expectedDigest: certificateDigest)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if delegate.rejectedCertificate { throw HueError.certificateMismatch }
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw HueError.unreachable
        }

        guard let http = response as? HTTPURLResponse else { throw HueError.invalidResponse }
        switch http.statusCode {
        case 200...299:
            return (data, delegate.observedDigest)
        case 401, 403:
            throw HueError.authorization
        case 404:
            throw HueError.unsupportedBridge
        default:
            throw HueError.requestRejected
        }
    }

    private static func localHost(from input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = value.contains("://") ? value : "https://\(value)"
        guard let parts = URLComponents(string: address),
              parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              let rawHost = parts.host?.lowercased() else {
            throw HueError.invalidAddress
        }

        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        if host.hasSuffix(".local"), host.utf8.count <= 253 {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            let valid = labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }
            if valid { return host }
        }

        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        let values = octets.compactMap { octet -> UInt8? in
            guard let number = UInt8(octet), String(number) == octet else { return nil }
            return number
        }
        guard octets.count == 4, values.count == 4 else { throw HueError.invalidAddress }
        let isPrivate = values[0] == 10
            || (values[0] == 172 && (16...31).contains(values[1]))
            || (values[0] == 192 && values[1] == 168)
            || (values[0] == 169 && values[1] == 254)
        guard isPrivate else { throw HueError.invalidAddress }
        return host
    }

    private static func isValidKey(_ key: String) -> Bool {
        (1...256).contains(key.utf8.count) && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    private enum Method: String {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
    }

    private struct PairRequest: Encodable {
        let devicetype: String
    }

    private struct PairResponse: Decodable {
        struct Success: Decodable { let username: String }
        struct Failure: Decodable { let type: Int }
        let success: Success?
        let error: Failure?
    }

    private struct CLIPResponse<Value: Decodable>: Decodable {
        struct Failure: Decodable { let description: String? }
        let data: [Value]?
        let errors: [Failure]
    }

    private struct LightAction: Encodable {
        struct Power: Encodable { let on: Bool }
        struct Dimming: Encodable { let brightness: Int }
        let on: Power
        let dimming: Dimming?
    }

    private struct SceneAction: Encodable {
        struct Recall: Encodable { let action: String }
        let recall: Recall
    }
}

private extension HueClient {
    struct ResourceReference: Decodable {
        let rid: String
        let rtype: String
    }

    struct Resource: Decodable {
        private static let namedTypes: Set<String> = [
            "device", "light", "scene", "smart_scene", "room", "zone", "grouped_light", "bridge_home",
        ]
        private static let ownedTypes: Set<String> = ["light", "grouped_light", "zigbee_connectivity"]

        struct Metadata: Decodable { let name: String? }
        struct Power: Decodable { let on: Bool }
        struct Dimming: Decodable { let brightness: Double? }
        struct Color: Decodable { let gamut: TransferLight.Gamut? }
        struct TransferTemperature: Decodable { let mirek: Int? }
        struct ProductData: Decodable {
            let modelID: String?
            let productName: String?

            enum CodingKeys: String, CodingKey {
                case modelID = "model_id"
                case productName = "product_name"
            }
        }

        let id: String
        let type: String
        let metadata: Metadata?
        let owner: ResourceReference?
        let group: ResourceReference?
        let services: [ResourceReference]?
        let children: [ResourceReference]?
        let on: Power?
        let dimming: Dimming?
        let productData: ProductData?
        let connectivityStatus: String?
        let legacyID: String?
        let macAddress: String?
        let color: Color?
        let transferTemperature: TransferTemperature?

        var name: String? {
            guard let name = metadata?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            return name
        }

        enum CodingKeys: String, CodingKey {
            case id, type, metadata, owner, group, services, children, on, dimming, status
            case productData = "product_data"
            case legacyID = "id_v1"
            case macAddress = "mac_address"
            case color
            case transferTemperature = "color_temperature"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            type = try values.decode(String.self, forKey: .type)
            metadata = Self.namedTypes.contains(type) ? try values.decodeIfPresent(Metadata.self, forKey: .metadata) : nil
            owner = Self.ownedTypes.contains(type) ? try values.decodeIfPresent(ResourceReference.self, forKey: .owner) : nil
            group = type == "scene" || type == "smart_scene"
                ? try values.decodeIfPresent(ResourceReference.self, forKey: .group) : nil
            services = type == "device" ? try values.decodeIfPresent([ResourceReference].self, forKey: .services) : nil
            children = type == "room" ? try values.decodeIfPresent([ResourceReference].self, forKey: .children) : nil
            on = type == "light" ? try values.decodeIfPresent(Power.self, forKey: .on) : nil
            dimming = type == "light" ? try values.decodeIfPresent(Dimming.self, forKey: .dimming) : nil
            productData = type == "device" ? try values.decodeIfPresent(ProductData.self, forKey: .productData) : nil
            connectivityStatus = type == "zigbee_connectivity"
                ? try values.decodeIfPresent(String.self, forKey: .status) : nil
            legacyID = try values.decodeIfPresent(String.self, forKey: .legacyID)
            macAddress = type == "zigbee_connectivity"
                ? try values.decodeIfPresent(String.self, forKey: .macAddress) : nil
            color = type == "light" ? try values.decodeIfPresent(Color.self, forKey: .color) : nil
            transferTemperature = type == "light"
                ? try values.decodeIfPresent(TransferTemperature.self, forKey: .transferTemperature) : nil
        }
    }

    static func snapshot(from resources: [Resource]) -> HueSnapshot {
        let byID = Dictionary(resources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let connectivity = Dictionary(resources.compactMap { resource -> (String, String)? in
            guard let owner = resource.owner?.rid, let status = resource.connectivityStatus else { return nil }
            return (owner, status)
        }, uniquingKeysWith: { first, _ in first })
        let lightResources = resources.filter { $0.type == "light" }
        let lightOwners = Set(lightResources.compactMap(\.owner?.rid))
        var roomNamesByDevice: [String: String] = [:]
        for room in resources where room.type == "room" {
            guard let name = room.name else { continue }
            for child in room.children ?? [] where child.rtype == "device" {
                roomNamesByDevice[child.rid] = name
            }
        }

        let lights = lightResources.map { resource in
            let device = resource.owner.flatMap { byID[$0.rid] }
            let roomName = resource.owner.flatMap { roomNamesByDevice[$0.rid] }
            let status = resource.owner.flatMap { connectivity[$0.rid] }
            let brightness = resource.dimming?.brightness.map { Int(min(100, max(0, $0)).rounded()) }
            let available = resource.on != nil && status != "disconnected" && status != "connectivity_issue"
            return Light(id: resource.id, name: device?.name ?? resource.name ?? "Hue-Lampe", roomName: roomName,
                         isOn: resource.on?.on ?? false, brightnessPercent: brightness,
                         isAvailable: available, supportsDimming: resource.dimming != nil)
        }.sorted { namesInOrder($0.name, $0.id, $1.name, $1.id) }

        let scenes = resources.filter { $0.type == "scene" || $0.type == "smart_scene" }.map { resource in
            let group = resource.group.flatMap { byID[$0.rid] }
            let groupName = group?.name ?? group?.owner.flatMap { byID[$0.rid]?.name }
            return HueScene(id: resource.id, name: resource.name ?? "Hue-Szene",
                            groupName: groupName, isSmart: resource.type == "smart_scene")
        }.sorted { namesInOrder($0.name, $0.id, $1.name, $1.id) }

        let devices = resources.filter { $0.type == "device" && !lightOwners.contains($0.id) }.compactMap { resource -> HueDevice? in
            let services = Set(resource.services?.map(\.rtype) ?? [])
            guard !services.contains("bridge"), !services.contains("light") else { return nil }
            let model = resource.productData?.productName ?? resource.productData?.modelID
            return HueDevice(id: resource.id, name: resource.name ?? model ?? "Hue-Gerät",
                             model: model, kind: deviceKind(services))
        }.sorted { namesInOrder($0.name, $0.id, $1.name, $1.id) }

        return HueSnapshot(lights: lights, scenes: scenes, devices: devices)
    }

    static func namesInOrder(_ lhsName: String, _ lhsID: String, _ rhsName: String, _ rhsID: String) -> Bool {
        let order = lhsName.localizedStandardCompare(rhsName)
        return order == .orderedSame ? lhsID < rhsID : order == .orderedAscending
    }

    static func deviceKind(_ services: Set<String>) -> String? {
        if services.contains("camera_motion") { return "Kamera" }
        if services.contains("contact") { return "Kontaktsensor" }
        if services.contains("motion") { return "Bewegungsmelder" }
        if services.contains("button") || services.contains("relative_rotary") { return "Schalter" }
        if services.contains("light_level") { return "Lichtsensor" }
        if services.contains("temperature") { return "Temperatursensor" }
        return nil
    }
}

private final class BridgeDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String
    private let expectedDigest: Data?
    private let lock = NSLock()
    private var certificateDigest: Data?
    private var certificateRejected = false

    init(host: String, expectedDigest: Data?) {
        self.host = host
        self.expectedDigest = expectedDigest
    }

    var observedDigest: Data? {
        lock.lock()
        defer { lock.unlock() }
        return certificateDigest
    }

    var rejectedCertificate: Bool {
        lock.lock()
        defer { lock.unlock() }
        return certificateRejected
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        let challengeHost = space.host.lowercased()
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challengeHost == host || challengeHost == "\(host).",
              let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let digest = Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
        lock.lock()
        // Only the link-button request has no saved pin, and it carries no application key.
        let accepted = (expectedDigest ?? certificateDigest).map { $0 == digest } ?? true
        if accepted {
            certificateDigest = digest
        } else {
            certificateRejected = true
        }
        lock.unlock()
        completionHandler(accepted ? .useCredential : .cancelAuthenticationChallenge,
                          accepted ? URLCredential(trust: trust) : nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private enum HueError: LocalizedError {
    case invalidAddress, linkButtonRequired, pairingRejected, certificateMismatch, unreachable
    case authorization, unsupportedBridge, requestRejected, invalidResponse, invalidResource

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "Gib die lokale IP-Adresse oder den .local-Namen der Hue Bridge ein."
        case .linkButtonRequired:
            return "Drücke die Taste an der Hue Bridge und tippe dann erneut auf Verbinden."
        case .pairingRejected:
            return "Die Hue Bridge konnte Hauslicht nicht koppeln. Prüfe die Bridge-Adresse."
        case .certificateMismatch:
            return "Das Zertifikat der Hue Bridge konnte nicht bestätigt werden. Prüfe die Adresse und kopple die Bridge erneut."
        case .unreachable:
            return "Die Hue Bridge antwortet nicht. Prüfe die Adresse, das WLAN und den Zugriff aufs lokale Netzwerk."
        case .authorization:
            return "Die Hue Bridge verweigert den Zugriff. Kopple sie erneut."
        case .unsupportedBridge:
            return "Unter dieser Adresse antwortet keine Hue Bridge mit API v2."
        case .requestRejected:
            return "Die Hue Bridge hat den Befehl abgelehnt."
        case .invalidResponse:
            return "Die Hue Bridge hat eine unerwartete Antwort gesendet."
        case .invalidResource:
            return "Das Gerät oder die Szene ist nicht mehr verfügbar. Lade die Liste neu."
        }
    }
}
