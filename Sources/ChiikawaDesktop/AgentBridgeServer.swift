import Foundation
import Network

/// Lightweight localhost-only HTTP server (127.0.0.1:<port>) that receives AI agent
/// lifecycle events from Claude Code hooks, Gemini CLI hooks, or the Chiikawa MCP server.
public final class AgentBridgeServer {
    public struct EventPayload: Codable {
        public let tool: String?
        public let state: String
        public let message: String?
        public let character: String?
    }

    public typealias EventHandler = (_ payload: EventPayload) -> [String: Any]
    public typealias StatusProvider = () -> [String: Any]

    private let port: UInt16
    private let queue = DispatchQueue(label: "com.chiikawa.desktop.agent-bridge", qos: .utility)
    private var listener: NWListener?
    private let onEvent: EventHandler
    private let onStatus: StatusProvider
    private let onWake: StatusProvider?

    public init(port: Int, onEvent: @escaping EventHandler, onStatus: @escaping StatusProvider, onWake: StatusProvider? = nil) {
        self.port = UInt16(clamping: port)
        self.onEvent = onEvent
        self.onStatus = onStatus
        self.onWake = onWake
    }

    public func start() {
        guard listener == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            NSLog("[ChiikawaDesktop] AgentBridgeServer invalid port: \(port)")
            return
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        do {
            let newListener = try NWListener(using: params)
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    NSLog("[ChiikawaDesktop] AgentBridgeServer listening on http://127.0.0.1:\(self.port)")
                case .failed(let error):
                    NSLog("[ChiikawaDesktop] AgentBridgeServer failed: \(error)")
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            newListener.start(queue: queue)
            self.listener = newListener
        } catch {
            NSLog("[ChiikawaDesktop] Failed to start AgentBridgeServer on 127.0.0.1:\(port): \(error)")
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let chunk {
                accumulated.append(chunk)
            }

            let separator = Data("\r\n\r\n".utf8)
            if let headerRange = accumulated.range(of: separator) {
                let headerData = accumulated[..<headerRange.lowerBound]
                let bodyStart = headerRange.upperBound
                let headerText = String(data: headerData, encoding: .utf8) ?? ""
                let contentLength = Self.parseContentLength(from: headerText)
                let bodyLength = accumulated.count - bodyStart

                if bodyLength >= contentLength || isComplete {
                    let bodyData = accumulated[bodyStart..<min(accumulated.count, bodyStart + contentLength)]
                    self.route(headerText: headerText, bodyData: Data(bodyData), connection: connection)
                    return
                }
            }

            if isComplete || accumulated.count > 65536 {
                self.sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "Malformed HTTP request"], on: connection)
                return
            }

            self.receiveRequest(on: connection, buffer: accumulated)
        }
    }

    private static func parseContentLength(from headerText: String) -> Int {
        for line in headerText.split(separator: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let value = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return max(0, Int(value) ?? 0)
            }
        }
        return 0
    }

    private func route(headerText: String, bodyData: Data, connection: NWConnection) {
        let requestLine = headerText.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "Invalid request line"], on: connection)
            return
        }

        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        if method == "OPTIONS" {
            sendEmptyCORS(status: "204 No Content", on: connection)
            return
        }

        if method == "GET" && path == "/health" {
            sendJSON(status: "200 OK", payload: [
                "ok": true,
                "app": "ChiikawaDesktop",
                "port": Int(port)
            ], on: connection)
            return
        }

        if method == "GET" && path == "/status" {
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                let snapshot = self.onStatus()
                self.queue.async {
                    self.sendJSON(status: "200 OK", payload: snapshot, on: connection)
                }
            }
            return
        }

        if method == "POST" && path == "/app/wake" {
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                let result = self.onWake?() ?? ["ok": true, "wokeUp": false]
                self.queue.async {
                    self.sendJSON(status: "200 OK", payload: result, on: connection)
                }
            }
            return
        }

        if method == "POST" && path == "/agent/event" {
            do {
                let payload = try JSONDecoder().decode(EventPayload.self, from: bodyData)
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    let result = self.onEvent(payload)
                    self.queue.async {
                        self.sendJSON(status: "200 OK", payload: result, on: connection)
                    }
                }
            } catch {
                sendJSON(status: "400 Bad Request", payload: [
                    "ok": false,
                    "error": "Invalid JSON payload: \(error.localizedDescription)"
                ], on: connection)
            }
            return
        }

        sendJSON(status: "404 Not Found", payload: ["ok": false, "error": "Not found: \(method) \(path)"], on: connection)
    }

    private func sendEmptyCORS(status: String, on connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func sendJSON(status: String, payload: [String: Any], on connection: NWConnection) {
        let body = (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("{}".utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json; charset=utf-8\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)

        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
