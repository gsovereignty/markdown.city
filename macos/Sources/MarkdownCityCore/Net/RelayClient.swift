import Foundation

public struct RelayFailure: Error, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Transport used by the sync engine; RelayClient is the production implementation and tests can
/// substitute a deterministic fake.
public protocol RelayTransport {
    func publish(eventJson: String, to relayUrl: String) async throws -> String
    func fetch(filterJson: String, from relayUrl: String) async throws -> [String]
}

/// Minimal NIP-01 WebSocket client (EVENT/OK, REQ/EVENT/EOSE/CLOSE) built on URLSessionWebSocketTask.
public final class RelayClient {
    public init() {}

    private func makeTask(_ relayUrl: String, timeout: TimeInterval) throws -> (URLSession, URLSessionWebSocketTask) {
        guard let url = URL(string: relayUrl), let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss" else {
            throw RelayFailure("invalid relay url: \(relayUrl)")
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout + 5
        config.timeoutIntervalForResource = timeout + 10
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: url)
        task.resume()
        return (session, task)
    }

    private func withDeadline<T>(_ seconds: TimeInterval, _ body: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0.05, seconds) * 1_000_000_000))
                throw RelayFailure("timeout after \(seconds)s")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw RelayFailure("no result") }
            return first
        }
    }

    private func receiveText(_ task: URLSessionWebSocketTask) async throws -> String {
        let msg = try await task.receive()
        switch msg {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }

    /// Publishes a signed event JSON to one relay. Returns the relay's OK event id. Throws on rejection or timeout.
    public func publish(eventJson: String, to relayUrl: String, timeout: TimeInterval = 10) async throws -> String {
        let (session, task) = try makeTask(relayUrl, timeout: timeout)
        defer {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        let frame = "[\"EVENT\"," + eventJson + "]"
        return try await withDeadline(timeout) {
            try await task.send(.string(frame))
            while true {
                let text = try await self.receiveText(task)
                guard let data = text.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any], let kind = parsed.first as? String else { continue }
                if kind == "OK" {
                    let ok = (parsed.count > 2 && (parsed[2] as? Bool) == true)
                    if ok { return parsed.count > 1 ? (parsed[1] as? String ?? "") : "" }
                    let msg = parsed.count > 3 ? (parsed[3] as? String ?? "") : ""
                    if msg.lowercased().hasPrefix("duplicate") { return parsed.count > 1 ? (parsed[1] as? String ?? "") : "" }
                    throw RelayFailure("relay rejected event: \(msg)")
                }
                if kind == "NOTICE" || kind == "CLOSED" {
                    let msg = parsed.count > 1 ? String(describing: parsed[1]) : ""
                    throw RelayFailure("relay \(kind): \(msg)")
                }
            }
        }
    }

    /// Sends a REQ for the given filter JSON and returns raw event JSON strings until EOSE.
    public func fetch(filterJson: String, from relayUrl: String, timeout: TimeInterval = 20) async throws -> [String] {
        let (session, task) = try makeTask(relayUrl, timeout: timeout)
        defer {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        let subId = "mc-" + Hex.encode(Hex.randomBytes(8))
        let frame = "[\"REQ\",\(JsonUtil.escape(subId)),\(filterJson)]"
        let result: [String] = try await withDeadline(timeout) {
            try await task.send(.string(frame))
            var events: [String] = []
            while true {
                let text = try await self.receiveText(task)
                guard let data = text.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any], let kind = parsed.first as? String else { continue }
                if kind == "EVENT", parsed.count > 2, let sid = parsed[1] as? String, sid == subId {
                    if let evDict = parsed[2] as? [String: Any], let evData = try? JSONSerialization.data(withJSONObject: evDict), let evStr = String(data: evData, encoding: .utf8) {
                        events.append(evStr)
                    }
                } else if kind == "EOSE", parsed.count > 1, let sid = parsed[1] as? String, sid == subId {
                    return events
                } else if kind == "CLOSED", parsed.count > 1, let sid = parsed[1] as? String, sid == subId {
                    if events.isEmpty {
                        let msg = parsed.count > 2 ? String(describing: parsed[2]) : ""
                        throw RelayFailure("relay closed subscription: \(msg)")
                    }
                    return events
                }
            }
        }
        try? await task.send(.string("[\"CLOSE\",\(JsonUtil.escape(subId))]"))
        return result
    }
}

extension RelayClient: RelayTransport {
    public func publish(eventJson: String, to relayUrl: String) async throws -> String {
        try await publish(eventJson: eventJson, to: relayUrl, timeout: 10)
    }

    public func fetch(filterJson: String, from relayUrl: String) async throws -> [String] {
        try await fetch(filterJson: filterJson, from: relayUrl, timeout: 20)
    }
}
