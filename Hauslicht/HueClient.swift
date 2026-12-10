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
    let appData: String?
    let groupID: String?
    let targetLightIDs: Set<String>?
}

struct HueSceneGroup: Sendable {
    let id: String
    let name: String?
    let type: String
    let lightIDs: Set<String>
}

struct HueDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: String?
    let kind: String?
}

struct HueColorPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double

    var isValid: Bool {
        (0...1).contains(x) && (0...1).contains(y) && x + y > 0 && x + y <= 1.000_001
    }
}

struct HueSceneTarget: Codable, Equatable, Sendable {
    let lightID: String
    let on: Bool?
    let brightness: Double?
    let colorTemperature: Int?
    let xy: HueColorPoint?

    var isValid: Bool {
        UUID(uuidString: lightID) != nil
            && (on != nil || brightness != nil || colorTemperature != nil || xy != nil)
            && (brightness.map { (0...100).contains($0) } ?? true)
            && (colorTemperature.map { (1...65_534).contains($0) } ?? true)
            && (xy?.isValid ?? true)
            && (colorTemperature == nil || xy == nil)
    }
}

struct HueSnapshot: Sendable {
    let lights: [Light]
    let scenes: [HueScene]
    let devices: [HueDevice]
    let groups: [HueSceneGroup]
}

struct HueClient: Sendable {
    private let sessions = BridgeSessions()

    func pair(host input: String) async throws -> HueConnection {
        let host = try Self.localHost(from: input)
        let body = try JSONEncoder().encode(PairRequest(devicetype: "ray#iphone"))
        let pairing = BridgeSession(host: host, certificateDigest: nil)
        let (data, certificateDigest) = try await request(.post, using: pairing, path: ["api"], body: body)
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

    func setLight(id: String, on: Bool, brightness: Int?, at connection: HueConnection) async throws {
        let dimming = brightness.flatMap { value in
            on && value > 0 ? LightAction.Dimming(brightness: Double(min(value, 100))) : nil
        }
        let action = LightAction(on: .init(on: on), dimming: dimming, colorTemperature: nil, color: nil)
        try await updateLight(id: id, with: action, at: connection)
    }

    func turnOffAllLights(at connection: HueConnection) async throws {
        let homes: [Resource] = try await clip(.get, at: connection, path: ["bridge_home"])
        let groups = Set(homes.flatMap { $0.services ?? [] }
            .filter { $0.rtype == "grouped_light" }.map(\.rid))
        guard groups.count == 1, let id = groups.first, UUID(uuidString: id) != nil else {
            throw HueError.invalidResource
        }
        let action = LightAction(on: .init(on: false), dimming: nil, colorTemperature: nil, color: nil)
        let result: [ResourceReference] = try await clip(
            .put, at: connection, path: ["grouped_light", id], body: try JSONEncoder().encode(action)
        )
        guard result.contains(where: { $0.rtype == "grouped_light" && $0.rid.lowercased() == id.lowercased() }) else {
            throw HueError.invalidResponse
        }
    }

    func apply(_ target: HueSceneTarget, at connection: HueConnection) async throws {
        guard target.isValid else { throw HueError.invalidSceneTarget }
        try await updateLight(id: target.lightID, with: .init(target: target), at: connection)
    }

    private func updateLight(id: String, with action: LightAction, at connection: HueConnection) async throws {
        guard UUID(uuidString: id) != nil else { throw HueError.invalidResource }
        let result: [ResourceReference] = try await clip(
            .put, at: connection, path: ["light", id], body: try JSONEncoder().encode(action)
        )
        guard result.contains(where: { $0.rtype == "light" && $0.rid.lowercased() == id.lowercased() }) else {
            throw HueError.invalidResponse
        }
    }

    func recallScene(id: String, isSmart: Bool = false, at connection: HueConnection) async throws {
        guard UUID(uuidString: id) != nil else { throw HueError.invalidResource }
        let type = isSmart ? "smart_scene" : "scene"
        let action = SceneAction(recall: .init(action: isSmart ? "activate" : "active"))
        let result: [ResourceReference] = try await clip(
            .put, at: connection, path: [type, id],
            body: try JSONEncoder().encode(action)
        )
        guard result.contains(where: { $0.rtype == type && $0.rid.lowercased() == id.lowercased() }) else {
            throw HueError.invalidResponse
        }
    }

    func createSceneZone(name: String, lightIDs: Set<String>, at connection: HueConnection) async throws -> HueSceneGroup {
        guard !lightIDs.isEmpty, lightIDs.allSatisfy({ UUID(uuidString: $0) != nil }) else {
            throw HueError.invalidResource
        }
        let body = ZoneDefinition(
            metadata: .init(name: String(name.prefix(32)), archetype: "other"),
            children: lightIDs.sorted().map { .init(rid: $0.lowercased(), rtype: "light") }
        )
        let result: [ResourceReference] = try await clip(
            .post, at: connection, path: ["zone"], body: try JSONEncoder().encode(body)
        )
        guard let zone = result.first(where: { $0.rtype == "zone" }), UUID(uuidString: zone.rid) != nil else {
            throw HueError.invalidResponse
        }
        return HueSceneGroup(id: zone.rid, name: body.metadata.name, type: zone.rtype, lightIDs: Set(body.children.map(\.rid)))
    }

    func createScene(name: String, appData: String, group: HueSceneGroup, targets: [HueSceneTarget],
                     at connection: HueConnection) async throws -> String {
        let targetIDs = Set(targets.map { $0.lightID.lowercased() })
        guard !targets.isEmpty, targets.allSatisfy(\.isValid), targets.count == targetIDs.count,
              targetIDs == group.lightIDs else { throw HueError.invalidSceneTarget }
        guard UUID(uuidString: group.id) != nil, group.type == "room" || group.type == "zone",
              (1...16).contains(appData.utf8.count) else {
            throw HueError.invalidResource
        }
        let body = SceneDefinition(
            metadata: .init(name: String(name.prefix(32)), appdata: appData),
            group: .init(rid: group.id, rtype: group.type),
            actions: targets.map { target in
                .init(target: .init(rid: target.lightID.lowercased(), rtype: "light"), action: .init(target: target))
            }
        )
        let result: [ResourceReference] = try await clip(
            .post, at: connection, path: ["scene"], body: try JSONEncoder().encode(body)
        )
        guard let scene = result.first(where: { $0.rtype == "scene" }), UUID(uuidString: scene.rid) != nil else {
            throw HueError.invalidResponse
        }
        return scene.rid
    }

    func deleteScene(id: String, at connection: HueConnection) async throws {
        guard UUID(uuidString: id) != nil else { throw HueError.invalidResource }
        let _: [ResourceReference] = try await clip(.delete, at: connection, path: ["scene", id])
    }

    private func clip<Value: Decodable>(
        _ method: Method, at connection: HueConnection, path: [String] = [], body: Data? = nil
    ) async throws -> [Value] {
        let host = try Self.localHost(from: connection.host)
        guard Self.isValidKey(connection.applicationKey) else { throw HueError.authorization }
        guard connection.certificateDigest.count == 32 else { throw HueError.certificateMismatch }

        let session = await sessions.pinnedSession(host: host, certificateDigest: connection.certificateDigest)
        let (data, _) = try await request(
            method, using: session, path: ["clip", "v2", "resource"] + path,
            body: body, key: connection.applicationKey
        )
        let response = try JSONDecoder().decode(CLIPResponse<Value>.self, from: data)
        guard response.errors.isEmpty else { throw HueError.requestRejected }
        guard let values = response.data else { throw HueError.invalidResponse }
        return values
    }

    private func request(
        _ method: Method, using bridge: BridgeSession, path: [String], body: Data? = nil,
        key: String? = nil
    ) async throws -> (Data, Data?) {
        var address = URLComponents()
        address.scheme = "https"
        address.host = bridge.host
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

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await bridge.session.data(for: request)
        } catch {
            if bridge.delegate.rejectedCertificate { throw HueError.certificateMismatch }
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw HueError.unreachable
        }

        guard !bridge.delegate.rejectedCertificate else { throw HueError.certificateMismatch }
        guard let http = response as? HTTPURLResponse else { throw HueError.invalidResponse }
        switch http.statusCode {
        case 200...299:
            return (data, bridge.delegate.observedDigest)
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
        case delete = "DELETE"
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
        struct Dimming: Encodable { let brightness: Double }
        struct ColorTemperature: Encodable { let mirek: Int }
        struct Color: Encodable { let xy: HueColorPoint }
        let on: Power?
        let dimming: Dimming?
        let colorTemperature: ColorTemperature?
        let color: Color?

        init(on: Power?, dimming: Dimming?, colorTemperature: ColorTemperature?, color: Color?) {
            self.on = on
            self.dimming = dimming
            self.colorTemperature = colorTemperature
            self.color = color
        }

        init(target: HueSceneTarget) {
            let brightness = target.on == false && target.brightness == 0 ? nil : target.brightness
            self.init(
                on: target.on.map { .init(on: $0) },
                dimming: brightness.map { .init(brightness: $0) },
                colorTemperature: target.colorTemperature.map { .init(mirek: $0) },
                color: target.xy.map { .init(xy: $0) }
            )
        }

        enum CodingKeys: String, CodingKey {
            case on, dimming, color
            case colorTemperature = "color_temperature"
        }
    }

    private struct SceneAction: Encodable {
        struct Recall: Encodable { let action: String }
        let recall: Recall
    }

    private struct ZoneDefinition: Encodable {
        struct Metadata: Encodable {
            let name: String
            let archetype: String
        }

        let type = "zone"
        let metadata: Metadata
        let children: [ResourceReference]
    }

    private struct SceneDefinition: Encodable {
        struct Metadata: Encodable {
            let name: String
            let appdata: String
        }

        struct Action: Encodable {
            let target: ResourceReference
            let action: LightAction
        }

        let type = "scene"
        let metadata: Metadata
        let group: ResourceReference
        let actions: [Action]
    }
}

private extension HueClient {
    struct ResourceReference: Codable {
        let rid: String
        let rtype: String
    }

    struct Resource: Decodable {
        private static let namedTypes: Set<String> = [
            "device", "light", "scene", "smart_scene", "room", "zone", "grouped_light", "bridge_home",
        ]
        private static let ownedTypes: Set<String> = ["light", "grouped_light", "zigbee_connectivity"]

        struct Metadata: Decodable {
            let name: String?
            let appdata: String?
        }
        struct SceneActionTarget: Decodable { let target: ResourceReference }
        struct Power: Decodable { let on: Bool }
        struct Dimming: Decodable { let brightness: Double? }
        struct ColorTemperature: Decodable {
            let mirek: Int?
            let mirekValid: Bool?

            enum CodingKeys: String, CodingKey {
                case mirek
                case mirekValid = "mirek_valid"
            }
        }
        struct Color: Decodable { let xy: HueColorPoint? }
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
        let actions: [SceneActionTarget]?
        let services: [ResourceReference]?
        let children: [ResourceReference]?
        let on: Power?
        let dimming: Dimming?
        let colorTemperature: ColorTemperature?
        let color: Color?
        let legacyID: String?
        let productData: ProductData?
        let connectivityStatus: String?
        let hardwareID: String?

        var name: String? {
            guard let name = metadata?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            return name
        }

        enum CodingKeys: String, CodingKey {
            case id, type, metadata, owner, group, actions, services, children, on, dimming, color, status
            case legacyID = "id_v1"
            case colorTemperature = "color_temperature"
            case productData = "product_data"
            case hardwareID = "mac_address"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            type = try values.decode(String.self, forKey: .type)
            metadata = Self.namedTypes.contains(type) ? try values.decodeIfPresent(Metadata.self, forKey: .metadata) : nil
            owner = Self.ownedTypes.contains(type) ? try values.decodeIfPresent(ResourceReference.self, forKey: .owner) : nil
            group = type == "scene" || type == "smart_scene"
                ? try values.decodeIfPresent(ResourceReference.self, forKey: .group) : nil
            actions = type == "scene" ? try values.decodeIfPresent([SceneActionTarget].self, forKey: .actions) : nil
            services = ["device", "room", "zone", "bridge_home"].contains(type)
                ? try values.decodeIfPresent([ResourceReference].self, forKey: .services) : nil
            children = type == "room" || type == "zone"
                ? try values.decodeIfPresent([ResourceReference].self, forKey: .children) : nil
            on = type == "light" ? try values.decodeIfPresent(Power.self, forKey: .on) : nil
            dimming = type == "light" ? try values.decodeIfPresent(Dimming.self, forKey: .dimming) : nil
            colorTemperature = type == "light"
                ? try values.decodeIfPresent(ColorTemperature.self, forKey: .colorTemperature) : nil
            color = type == "light" ? try values.decodeIfPresent(Color.self, forKey: .color) : nil
            legacyID = type == "light" ? try values.decodeIfPresent(String.self, forKey: .legacyID) : nil
            productData = type == "device" ? try values.decodeIfPresent(ProductData.self, forKey: .productData) : nil
            connectivityStatus = type == "zigbee_connectivity"
                ? try values.decodeIfPresent(String.self, forKey: .status) : nil
            hardwareID = type == "zigbee_connectivity"
                ? try values.decodeIfPresent(String.self, forKey: .hardwareID) : nil
        }
    }

    static func snapshot(from resources: [Resource]) -> HueSnapshot {
        let byID = Dictionary(resources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let connectivity = Dictionary(resources.compactMap { resource -> (String, Resource)? in
            guard resource.type == "zigbee_connectivity", let owner = resource.owner?.rid else { return nil }
            return (owner, resource)
        }, uniquingKeysWith: { first, _ in first })
        let lightResources = resources.filter { $0.type == "light" }
        let lightOwners = Set(lightResources.compactMap(\.owner?.rid))
        let lightIDsByOwner = Dictionary(grouping: lightResources, by: { $0.owner?.rid }).mapValues { $0.map(\.id) }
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
            let zigbee = resource.owner.flatMap { connectivity[$0.rid] }
            let status = zigbee?.connectivityStatus
            let rawBrightness = resource.dimming?.brightness
            let brightness = rawBrightness.map { Int(min(100, max(0, $0)).rounded()) }
            let temperature = resource.colorTemperature.flatMap { state -> Int? in
                guard state.mirekValid != false, let mirek = state.mirek, (1...65_534).contains(mirek) else { return nil }
                return mirek
            }
            let xy = resource.color?.xy
            let available = resource.on != nil && status != "disconnected" && status != "connectivity_issue"
            return Light(id: resource.id, name: device?.name ?? resource.name ?? "Hue-Lampe", roomName: roomName,
                         isOn: resource.on?.on ?? false, brightnessPercent: brightness,
                         isAvailable: available, supportsDimming: resource.dimming != nil,
                         hueLegacyID: resource.legacyID, hueHardwareID: zigbee?.hardwareID, modelID: device?.productData?.modelID,
                         colorTemperature: temperature, xy: temperature == nil && xy?.isValid == true ? xy : nil,
                         hueBrightness: rawBrightness)
        }.sorted { namesInOrder($0.name, $0.id, $1.name, $1.id) }

        let scenes = resources.filter { $0.type == "scene" || $0.type == "smart_scene" }.map { resource in
            let group = resource.group.flatMap { byID[$0.rid] }
            let groupName = group?.name ?? group?.owner.flatMap { byID[$0.rid]?.name }
            let targetLightIDs = resource.actions.map { actions in
                Set(actions.map(\.target).filter { $0.rtype == "light" }.map { $0.rid.lowercased() })
            }
            return HueScene(id: resource.id, name: resource.name ?? "Hue-Szene",
                            groupName: groupName, isSmart: resource.type == "smart_scene", appData: resource.metadata?.appdata,
                            groupID: resource.group?.rid, targetLightIDs: targetLightIDs)
        }.sorted { namesInOrder($0.name, $0.id, $1.name, $1.id) }

        let groups = resources.filter { $0.type == "room" || $0.type == "zone" }.map { resource in
            let references = (resource.children ?? []) + (resource.services ?? [])
            let members = references.flatMap { reference -> [String] in
                switch reference.rtype {
                case "light":
                    return [reference.rid]
                case "device":
                    let deviceServices = byID[reference.rid]?.services ?? []
                    return (lightIDsByOwner[reference.rid] ?? []) + deviceServices.filter { $0.rtype == "light" }.map(\.rid)
                default:
                    return []
                }
            }
            return HueSceneGroup(id: resource.id, name: resource.name, type: resource.type,
                                 lightIDs: Set(members.map { $0.lowercased() }))
        }

        let devices = resources.filter { $0.type == "device" && !lightOwners.contains($0.id) }.compactMap { resource -> HueDevice? in
            let services = Set(resource.services?.map(\.rtype) ?? [])
            guard !services.contains("bridge"), !services.contains("light") else { return nil }
            let model = resource.productData?.productName ?? resource.productData?.modelID
            return HueDevice(id: resource.id, name: resource.name ?? model ?? "Hue-Gerät",
                             model: model, kind: deviceKind(services))
        }.sorted { namesInOrder($0.name, $0.id, $1.name, $1.id) }

        return HueSnapshot(lights: lights, scenes: scenes, devices: devices, groups: groups)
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

private actor BridgeSessions {
    private var current: BridgeSession?

    func pinnedSession(host: String, certificateDigest: Data) -> BridgeSession {
        if let current, current.host == host, current.certificateDigest == certificateDigest,
           !current.delegate.rejectedCertificate {
            return current
        }

        let session = BridgeSession(host: host, certificateDigest: certificateDigest)
        current = session
        return session
    }
}

private final class BridgeSession: Sendable {
    let host: String
    let certificateDigest: Data?
    let delegate: BridgeDelegate
    let session: URLSession

    init(host: String, certificateDigest: Data?) {
        self.host = host
        self.certificateDigest = certificateDigest
        let delegate = BridgeDelegate(host: host, expectedDigest: certificateDigest)
        self.delegate = delegate

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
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

enum HueError: LocalizedError, Equatable {
    case invalidAddress, linkButtonRequired, pairingRejected, certificateMismatch, unreachable
    case authorization, unsupportedBridge, requestRejected, invalidResponse, invalidResource
    case invalidSceneTarget

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "Gib die lokale IP-Adresse oder den .local-Namen der Hue Bridge ein."
        case .linkButtonRequired:
            return "Drücke die Taste an der Hue Bridge und tippe dann erneut auf Verbinden."
        case .pairingRejected:
            return "Die Hue Bridge konnte ray nicht koppeln. Prüfe die Bridge-Adresse."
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
        case .invalidSceneTarget:
            return "Die Szene enthält ungültige Einstellungen für eine Lampe."
        }
    }
}
