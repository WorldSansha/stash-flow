import Foundation

enum GatewayError: LocalizedError {
    case invalidURL
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "RIFE 网关地址无效，请在设置中检查"
        case let .serverError(msg):
            return msg
        }
    }
}

private struct StartSessionPayload: Encodable {
    let sceneId: String
    let streamUrl: String?
    let startSec: Double
    let multiplier: Int
    let maxHeight: Int
    let bitrateMbps: Int
    let enhance: String

    enum CodingKeys: String, CodingKey {
        case sceneId = "scene_id"
        case streamUrl = "stream_url"
        case startSec = "start_sec"
        case multiplier
        case maxHeight = "max_height"
        case bitrateMbps = "bitrate_mbps"
        case enhance
    }
}

final class RifeGatewayClient {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)
    }

    func fetchHealth(baseURL: String) async throws -> GatewayHealthResponse {
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/health") else {
            throw GatewayError.invalidURL
        }
        let (data, response) = try await WirelessDebug.data(for: URLRequest(url: url), using: session, operation: .health)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw GatewayError.serverError("网关未响应")
        }
        return try JSONDecoder().decode(GatewayHealthResponse.self, from: data)
    }

    func startSession(
        baseURL: String,
        sceneId: String,
        streamUrl: String?,
        startSec: Double,
        multiplier: Int,
        maxHeight: Int,
        bitrateMbps: Int,
        enhance: String = "off"
    ) async throws -> GatewaySessionResponse {
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/api/sessions") else {
            throw GatewayError.invalidURL
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(
            StartSessionPayload(
                sceneId: sceneId,
                streamUrl: streamUrl,
                startSec: max(0, startSec),
                multiplier: multiplier,
                maxHeight: maxHeight,
                bitrateMbps: bitrateMbps,
                enhance: enhance
            )
        )

        let (data, response) = try await WirelessDebug.data(for: req, using: session, operation: .start)
        guard let http = response as? HTTPURLResponse else {
            throw GatewayError.serverError("网络响应异常")
        }
        if !(200...299).contains(http.statusCode) {
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let detail = dict["detail"] as? String {
                throw GatewayError.serverError(detail)
            }
            let raw = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw GatewayError.serverError(raw)
        }
        return try JSONDecoder().decode(GatewaySessionResponse.self, from: data)
    }

    func fetchTelemetry(baseURL: String, sessionId: String) async throws -> GatewaySessionTelemetry {
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/api/sessions/\(sessionId)") else {
            throw GatewayError.invalidURL
        }
        let (data, response) = try await WirelessDebug.data(for: URLRequest(url: url), using: session, operation: .telemetry)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw GatewayError.serverError("无法获取会话状态")
        }
        return try JSONDecoder().decode(GatewaySessionTelemetry.self, from: data)
    }

    func stopSession(baseURL: String, sessionId: String) async {
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/api/sessions/\(sessionId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        _ = try? await WirelessDebug.data(for: req, using: session, operation: .stop)
    }
}
