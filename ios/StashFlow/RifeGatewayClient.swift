import Foundation

enum GatewayError: LocalizedError {
    case invalidURL
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "补帧网关地址无效，请在设置中检查"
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
    let targetFps: Double?
    let maxHeight: Int
    let targetWidth: Int
    let targetHeight: Int
    let bitrateMbps: Int
    let enhance: String
    let interpEngine: String?
    let vsrQuality: Int?
    let hdr: Bool
    let hdrLuminance: Int
    let hdrContrast: Int
    let hdrSaturation: Int
    let hdrDebanding: Bool
    let deinterlace: String
    let temporalDenoise: String

    enum CodingKeys: String, CodingKey {
        case sceneId = "scene_id"
        case streamUrl = "stream_url"
        case startSec = "start_sec"
        case multiplier
        case targetFps = "target_fps"
        case maxHeight = "max_height"
        case targetWidth = "target_width"
        case targetHeight = "target_height"
        case bitrateMbps = "bitrate_mbps"
        case enhance
        case interpEngine = "interp_engine"
        case vsrQuality = "vsr_quality"
        case hdr
        case hdrLuminance = "hdr_luminance"
        case hdrContrast = "hdr_contrast"
        case hdrSaturation = "hdr_saturation"
        case hdrDebanding = "hdr_debanding"
        case deinterlace
        case temporalDenoise = "temporal_denoise"
    }
}

final class RifeGatewayClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    func fetchHealth(baseURL: String) async throws -> GatewayHealthResponse {
        guard let url = StashAPI.endpointURL(baseURL: baseURL, path: "/health") else {
            throw GatewayError.invalidURL
        }
        let (data, response) = try await WirelessDebug.data(for: URLRequest(url: url), using: Self.session, operation: .health)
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
        effects: PlaybackEffects,
        maxHeight: Int,
        bitrateMbps: Int,
        vsrQuality: Int = 0,
        hdrLuminance: Int = 1000,
        hdrContrast: Int = 100,
        hdrSaturation: Int = 100,
        hdrDebanding: Bool = true,
        targetWidth: Int = 0,
        targetHeight: Int = 0
    ) async throws -> GatewaySessionResponse {
        guard let url = StashAPI.endpointURL(baseURL: baseURL, path: "/api/sessions") else {
            throw GatewayError.invalidURL
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let screenNative = maxHeight < 0 && targetWidth > 0 && targetHeight > 0
        req.httpBody = try JSONEncoder().encode(
            StartSessionPayload(
                sceneId: sceneId,
                streamUrl: streamUrl,
                startSec: max(0, startSec),
                multiplier: effects.interpolation.multiplier,
                targetFps: effects.interpolation.targetFps,
                maxHeight: screenNative ? 0 : max(0, maxHeight),
                targetWidth: screenNative ? targetWidth : 0,
                targetHeight: screenNative ? targetHeight : 0,
                bitrateMbps: bitrateMbps,
                enhance: effects.enhancement.rawValue,
                interpEngine: effects.interpolation.interpEngine,
                vsrQuality: vsrQuality > 0 ? vsrQuality : nil,
                hdr: effects.hdr,
                hdrLuminance: hdrLuminance,
                hdrContrast: hdrContrast,
                hdrSaturation: hdrSaturation,
                hdrDebanding: hdrDebanding,
                deinterlace: effects.deinterlace.rawValue,
                temporalDenoise: effects.temporalDenoise.rawValue
            )
        )

        let (data, response) = try await WirelessDebug.data(for: req, using: Self.session, operation: .start)
        guard let http = response as? HTTPURLResponse else {
            throw GatewayError.serverError("网络响应异常")
        }
        if !(200...299).contains(http.statusCode) {
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let detail = dict["detail"] as? String {
                throw GatewayError.serverError(detail)
            }
            throw GatewayError.serverError(StashAPI.truncatedErrorBody(from: data, statusCode: http.statusCode))
        }
        return try JSONDecoder().decode(GatewaySessionResponse.self, from: data)
    }

    func fetchTelemetry(baseURL: String, sessionId: String) async throws -> GatewaySessionTelemetry {
        guard let url = StashAPI.endpointURL(baseURL: baseURL, path: "/api/sessions/\(sessionId)") else {
            throw GatewayError.invalidURL
        }
        let (data, response) = try await WirelessDebug.data(for: URLRequest(url: url), using: Self.session, operation: .telemetry)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw GatewayError.serverError("无法获取会话状态")
        }
        return try JSONDecoder().decode(GatewaySessionTelemetry.self, from: data)
    }

    func stopSession(baseURL: String, sessionId: String) async {
        guard let url = StashAPI.endpointURL(baseURL: baseURL, path: "/api/sessions/\(sessionId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        _ = try? await WirelessDebug.data(for: req, using: Self.session, operation: .stop)
    }
}
