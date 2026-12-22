import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum CameraError: Error, LocalizedError {
    case notFound
    case rejected(code: Int, message: String)
    case badResponse
    case noLiveview

    var errorDescription: String? {
        switch self {
        case .notFound: return "Камерата не е пронајдена на оваа Wi‑Fi мрежа."
        case .rejected(let code, let message): return "Камерата одби: \(message) (\(code))"
        case .badResponse: return "Неочекуван одговор од камерата."
        case .noLiveview: return "Камерата не нуди слика во живо."
        }
    }
}

/// Addresses published in the camera's UPnP device description.
struct DeviceDescription: Equatable {
    var name: String
    var apiBase: URL
    var liveview: URL?

    init(name: String, apiBase: URL, liveview: URL?) {
        self.name = name
        self.apiBase = apiBase
        self.liveview = liveview
    }

    init?(xml: String) {
        guard let base = Self.value("X_ScalarWebAPI_ActionList_URL", in: xml),
              let url = URL(string: base) else { return nil }
        apiBase = url
        name = Self.value("friendlyName", in: xml) ?? "Sony"
        liveview = Self.value("X_ScalarWebAPI_LiveView_URL", in: xml).flatMap { URL(string: $0) }
    }

    private static func value(_ tag: String, in xml: String) -> String? {
        let pattern = "<(?:[A-Za-z0-9]+:)?\(tag)>([^<]*)</"
        guard let range = xml.range(of: pattern, options: .regularExpression) else { return nil }
        let element = xml[range]
        guard let open = element.firstIndex(of: ">"), let close = element.lastIndex(of: "<") else { return nil }
        let text = element[element.index(after: open)..<close]
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// JSON-RPC client for Sony's Camera Remote API.
actor SonyClient {
    let device: DeviceDescription
    /// Shared and never invalidated: starting a request on an invalidated session crashes the app.
    private static let session = makeSession()
    private var closed = false
    private var nextID = 1

    init(device: DeviceDescription) {
        self.device = device
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false // the camera's Wi-Fi has no internet; never fall back to 5G
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }

    /// Unicast probing of known addresses. SSDP would need Apple's multicast entitlement.
    static func discover(host: String) async throws -> SonyClient {
        for path in [":64321/DmsRmtDesc.xml", ":64321/dd.xml", ":61000/scalarwebapi_dd.xml"] {
            try Task.checkCancellation()
            guard let url = URL(string: "http://\(host)\(path)") else { throw CameraError.notFound }
            if let (data, _) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 3)),
               let device = DeviceDescription(xml: String(decoding: data, as: UTF8.self)) {
                return SonyClient(device: device)
            }
        }
        for port in [10000, 8080] {
            try Task.checkCancellation()
            guard let base = URL(string: "http://\(host):\(port)/sony") else { continue }
            let client = SonyClient(device: DeviceDescription(name: "Sony", apiBase: base, liveview: nil))
            if (try? await client.availableApis()) != nil { return client }
        }
        throw CameraError.notFound
    }

    @discardableResult
    func call(_ method: String, _ params: [Any] = [], timeout: TimeInterval = 8) async throws -> [Any] {
        guard !closed else { throw CancellationError() }
        let id = nextID
        nextID += 1
        var request = URLRequest(url: device.apiBase.appendingPathComponent("camera"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["method": method, "params": params, "id": id, "version": "1.0"])
        let (data, _) = try await Self.session.data(for: request)
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CameraError.badResponse
        }
        if let error = object["error"] as? [Any] {
            throw CameraError.rejected(code: error.first as? Int ?? -1,
                                       message: error.dropFirst().first as? String ?? "?")
        }
        guard let result = (object["result"] ?? object["results"]) as? [Any] else { throw CameraError.badResponse }
        return result
    }

    func availableApis() async throws -> Set<String> {
        guard let names = try await call("getAvailableApiList", timeout: 4).first as? [String] else {
            throw CameraError.badResponse
        }
        return Set(names)
    }

    /// size: "M" is smaller and quicker, "L" sharper. Used only if the camera offers a choice.
    func startLiveview(apis: Set<String>, size: String) async throws -> URL {
        var result: [Any]?
        if apis.contains("startLiveviewWithSize") {
            result = try? await call("startLiveviewWithSize", [size])
        }
        if result == nil, apis.contains("startLiveview") || device.liveview == nil {
            result = try? await call("startLiveview")
        }
        if let text = result?.first as? String, let url = URL(string: text) { return url }
        if let url = device.liveview { return url }
        throw CameraError.noLiveview
    }

    /// Reads one exposure setting directly, for cameras which leave it out of getEvent.
    func setting(_ name: String) async -> ExposureSetting? {
        guard let result = try? await call("getAvailable\(name)"), result.count >= 2 else { return nil }
        var setting = ExposureSetting()
        CameraState.update(&setting, result[0], result[1])
        return setting
    }

    func close() { closed = true }
}
