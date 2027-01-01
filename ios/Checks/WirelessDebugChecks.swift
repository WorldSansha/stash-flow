import Foundation

// Run the production sender and sampler without contacting a real LAN or Stash.
private final class Capture: URLProtocol {
    static let lock = NSLock()
    static var batches: [Data] = []
    static var count: Int { lock.withLock { batches.count } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let debug = url.path == "/api/debug/events"
        if debug {
            precondition(url.host == "192.168.1.50" && request.httpMethod == "POST")
            for header in ["ApiKey", "Authorization", "Cookie"] {
                precondition(request.value(forHTTPHeaderField: header) == nil)
            }
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 4096)
                while true {
                    let n = stream.read(&bytes, maxLength: 4096)
                    if n <= 0 { break }
                    data.append(contentsOf: bytes.prefix(n))
                }
            }
            precondition(!data.isEmpty && !String(decoding: data, as: UTF8.self).contains("PRIVATE"))
            Self.lock.withLock { Self.batches.append(data) }
        }
        let response = HTTPURLResponse(url: url, statusCode: debug ? 204 : 403, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@main
struct WirelessDebugChecks {
    @MainActor
    static func main() async throws {
        for invalid in ["https://example.org", "http://10.1.2.3@public.invalid",
                        "http://192.168.1.1?key=PRIVATE", "http://192.168.1.1/path",
                        "http://172.32.0.1", "http://127.0.0.1", "http://10.0.1", "ftp://10.1.1.1"] {
            precondition(WirelessDebug.destination(invalid) == nil)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Capture.self]
        let debug = WirelessDebug(configuration: config)
        let gateway = "http://192.168.1.50:9905"
        precondition(debug.endpoint == nil && !WirelessDebug.recording)
        WirelessDebug.record(.seek)
        debug.enable(gateway: "http://172.15.1.1")
        precondition(!WirelessDebug.recording)
        debug.enable(gateway: gateway)
        precondition(WirelessDebug.recording)
        let client = URLSession(configuration: config)
        var request = URLRequest(url: URL(string: "https://stash.invalid/PRIVATE")!)
        request.setValue("PRIVATE", forHTTPHeaderField: "ApiKey")
        request.httpMethod = "POST"
        request.httpBody = Data("PRIVATE".utf8)
        let (_, response) = try await WirelessDebug.data(for: request, using: client, operation: .query)
        precondition((response as? HTTPURLResponse)?.statusCode == 403)
        for _ in 0..<100 {
            if Capture.count >= 2 && debug.status.hasPrefix("已连接") { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        precondition(debug.status.hasPrefix("已连接"))
        WirelessDebug.record(.seek)
        debug.setForeground(false)
        precondition(!WirelessDebug.recording)
        let paused = Capture.count
        WirelessDebug.record(.seek)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        precondition(Capture.count == paused)
        debug.setForeground(true)
        try await Task.sleep(nanoseconds: 7_000_000_000)
        debug.disable()
        let stopped = Capture.count
        debug.setForeground(true)
        WirelessDebug.record(.seek)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        precondition(!WirelessDebug.recording && Capture.count == stopped)
        let batches = Capture.lock.withLock { Capture.batches }
        let events = try batches.flatMap { data -> [[String: Any]] in
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            return json["events"] as! [[String: Any]]
        }
        let names = events.compactMap { $0["event"] as? String }
        precondition(names.contains("enabled") && names.contains("foreground") && names.contains("performance"))
        precondition(!names.contains("seek"))
        let sample = events.first { $0["event"] as? String == "request" }
        precondition((sample?["values"] as? [String: Int])?["status"] == 403)
        print("Passed wireless debug LAN restrictions, opt-in, transport redaction, sampling, pause and stop.")
    }
}
