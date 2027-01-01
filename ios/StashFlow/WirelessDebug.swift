import Combine
import Foundation

// The payload has no free-form text fields. Never pass a request, an error
// description or a media identifier to the event encoder.
enum DebugEvent: String, Codable {
    case enabled, foreground, screen, action, request, playback, seek, performance
    case playerState = "player_state", playerError = "player_error", playerStats = "player_stats"
    case memoryWarning = "memory_warning", previousExit = "previous_exit"
}

private struct DebugSample: Encodable {
    let time_ms = Int(Date().timeIntervalSince1970 * 1000)
    let event: DebugEvent
    let values: [String: Int]
}

private struct DebugBatch: Encodable {
    let session: String
    let build: String
    let events: [DebugSample]
}

// Requests can finish on any executor. Keep them off the main thread, and
// discard requests spanning a pause, a server switch or a new recording.
private final class DebugBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var id: UUID?
    private var events: [DebugSample] = []

    var recording: UUID? { lock.withLock { id } }

    func reset(to next: UUID?) {
        lock.withLock {
            id = next
            events.removeAll()
        }
    }

    func append(_ event: DebugEvent, _ values: [String: Int], for recording: UUID? = nil) {
        lock.withLock {
            guard let id, recording == nil || recording == id else { return }
            if events.count == 120 { events.removeFirst() }
            events.append(DebugSample(event: event, values: values))
        }
    }

    func next() -> [DebugSample] {
        lock.withLock {
            let batch = Array(events.prefix(40))
            events.removeFirst(batch.count)
            return batch
        }
    }
}

private final class DebugTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class WirelessDebug: ObservableObject {
    static let shared = WirelessDebug(configuration: .ephemeral)
    nonisolated private static let buffer = DebugBuffer()
    @Published private(set) var endpoint: URL?
    @Published private(set) var status = ""
    private var sender: Task<Void, Never>?
    private var transport: URLSession?
    private let configuration: URLSessionConfiguration
    private let performance = DebugPerformance()
    private let interruptedKey = "wirelessDebugInForeground"
    private var session = ""
    private var sent = 0

    init(configuration: URLSessionConfiguration) {
        self.configuration = configuration
    }

    // A numeric, private IPv4 address avoids resolving the gateway to a public host.
    nonisolated static func destination(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path == "" || parts.path == "/", let host = parts.host,
              (1...65535).contains(parts.port ?? 80), let url = parts.url else { return nil }
        let bytes = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard bytes.count == 4, bytes.map({ String($0) }).joined(separator: ".") == host,
              bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
                  || (bytes[0] == 192 && bytes[1] == 168) else { return nil }
        return url.appendingPathComponent("api/debug/events")
    }

    nonisolated static var recording: Bool { buffer.recording != nil }

    nonisolated static func record(_ event: DebugEvent, values: [String: Int] = [:]) {
        buffer.append(event, values)
    }

    enum Operation: Int {
        case query = 1, mutation, health, start, telemetry, stop
    }

    nonisolated static func data(for request: URLRequest, using client: URLSession,
                                 operation: Operation) async throws -> (Data, URLResponse) {
        guard let id = buffer.recording else { return try await client.data(for: request) }
        let begin = ProcessInfo.processInfo.systemUptime
        var status = 0
        var code = 0
        defer {
            buffer.append(.request, [
                "service": operation == .query || operation == .mutation ? 1 : 2,
                "operation": operation.rawValue, "status": status, "code": code,
                "duration_ms": Int((ProcessInfo.processInfo.systemUptime - begin) * 1000)
            ], for: id)
        }
        do {
            let result = try await client.data(for: request)
            status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            return result
        } catch {
            code = (error as NSError).code
            throw error
        }
    }

    func enable(gateway: String) {
        guard endpoint == nil, let destination = Self.destination(gateway) else { return }
        endpoint = destination
        session = UUID().uuidString.lowercased()
        sent = 0
        resume(initial: true)
    }

    func disable() {
        guard endpoint != nil else { return }
        pause()
        endpoint = nil
        status = ""
        session = ""
    }

    func setForeground(_ allowed: Bool) {
        guard endpoint != nil else { return }
        if allowed { resume(initial: false) } else { pause() }
    }

    private func pause() {
        Self.buffer.reset(to: nil)
        sender?.cancel()
        sender = nil
        transport?.invalidateAndCancel()
        transport = nil
        performance.stop()
        UserDefaults.standard.removeObject(forKey: interruptedKey)
        status = "调试已暂停"
    }

    private func resume(initial: Bool) {
        guard let endpoint, sender == nil else { return }
        let config = configuration
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 5
        let client = URLSession(configuration: config, delegate: DebugTransport(), delegateQueue: nil)
        transport = client
        status = "正在连接调试网关…"
        Self.buffer.reset(to: UUID())
        Self.record(initial ? .enabled : .foreground)
        // A forced exit can leave this flag too. It is not proof of a crash.
        if initial && UserDefaults.standard.bool(forKey: interruptedKey) { Self.record(.previousExit) }
        UserDefaults.standard.set(true, forKey: interruptedKey)
        performance.start()
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        sender = Task {
            var batch: [DebugSample] = []
            while !Task.isCancelled {
                if batch.isEmpty { batch = Self.buffer.next() }
                if !batch.isEmpty {
                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    do {
                        request.httpBody = try JSONEncoder().encode(DebugBatch(session: session, build: build, events: batch))
                        let (_, response) = try await client.data(for: request)
                        guard !Task.isCancelled else { return }
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        if code == 204 {
                            sent += batch.count
                            status = "已连接 · 已发送 \(sent) 条"
                            batch.removeAll()
                        } else {
                            status = code == 404 ? "网关未启用无线调试，请更新并重启网关" : "网关返回 HTTP \(code)，正在重试"
                            if code == 413 || code == 422 { batch.removeAll() }
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        status = "无法连接网关，正在重试"
                    }
                }
                try? await Task.sleep(nanoseconds: batch.isEmpty ? 1_000_000_000 : 4_000_000_000)
            }
        }
    }
}
