import Foundation

/// Incrementally decodes SSE, including its blank-line event boundaries.
struct EventStreamDecoder {
    private var line = Data()
    private var payload = Data()
    private var name = "message"
    private let limit: Int

    init(limit: Int = 2_000_000) { self.limit = limit }

    mutating func receive(_ byte: UInt8) throws -> (name: String, data: Data)? {
        if byte != 10 {
            guard line.count < limit else { throw WorkspaceError("A streamed event is too large.") }
            line.append(byte)
            return nil
        }
        if line.last == 13 { line.removeLast() }
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            let event = payload.isEmpty ? nil : (name, payload)
            payload = Data()
            name = "message"
            return event
        }
        if line.starts(with: Data("event:".utf8)) {
            name = String(decoding: line.dropFirst(6), as: UTF8.self).trimmingCharacters(in: .whitespaces)
        } else if line.starts(with: Data("data:".utf8)) {
            let start = line.count > 5 && line[5] == 32 ? 6 : 5
            guard payload.count + line.count < limit else { throw WorkspaceError("A streamed event is too large.") }
            if !payload.isEmpty { payload.append(10) }
            payload.append(line.dropFirst(start))
        }
        return nil
    }
}

@MainActor
final class DirectMCPServer {
    let configuration: MCPConnection
    private var sessionID: String?
    private var protocolVersion = "2025-11-25"
    private var requestID = 0
    private let session: URLSession
    private let token: String?

    struct Tool {
        let name: String
        let alias: String
        let definition: [String: Any]
    }

    init(_ configuration: MCPConnection) {
        self.configuration = configuration
        token = Secrets.read(configuration.account)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        session = URLSession(configuration: config)
    }

    func discover() async throws -> [Tool] {
        let info = try await call("initialize", [
            "protocolVersion": protocolVersion, "capabilities": [:],
            "clientInfo": ["name": "Mobile Workspace", "version": "1.0"]
        ])
        guard let version = info["protocolVersion"] as? String,
              ["2025-11-25", "2025-06-18", "2025-03-26"].contains(version) else {
            throw WorkspaceError("This MCP server does not support a compatible Streamable HTTP protocol.")
        }
        protocolVersion = version
        _ = try await request("notifications/initialized", [:], id: nil)
        var cursor: String?
        var visited = Set<String>()
        var tools: [Tool] = []
        var seenCursors = Set<String>()
        repeat {
            let page = try await call("tools/list", cursor.map { ["cursor": $0] } ?? [:])
            guard let entries = page["tools"] as? [[String: Any]] else {
                throw WorkspaceError("The MCP server did not return a tool list.")
            }
            for entry in entries {
                guard let name = entry["name"] as? String, !name.isEmpty, visited.insert(name).inserted,
                      let schema = entry["inputSchema"] as? [String: Any], schema["type"] as? String == "object" else { continue }
                let safeName = name.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
                let alias = String(safeName.prefix(56)) + "_\(tools.count + 1)"
                let detail = (entry["description"] as? String) ?? name
                let definition: [String: Any] = [
                    "type": "function", "name": alias, "description": String(detail.prefix(2500)),
                    "strict": false, "parameters": schema
                ]
                tools.append(Tool(name: name, alias: alias, definition: definition))

            }
            cursor = page["nextCursor"] as? String
            if let cursor, !seenCursors.insert(cursor).inserted {
                throw WorkspaceError("The MCP server repeated a tool-list cursor.")
            }
        } while cursor != nil
        return tools
    }

    func run(_ name: String, arguments: [String: Any]) async throws -> String {
        let result = try await call("tools/call", ["name": name, "arguments": arguments])
        let content = (result["content"] as? [[String: Any]] ?? [])
            .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        var output = content.joined(separator: "\n")
        if let structured = result["structuredContent"], output.isEmpty {
            output = String(decoding: try JSONSerialization.data(withJSONObject: structured, options: [.fragmentsAllowed]), as: UTF8.self)
        }
        if output.isEmpty { output = "The server returned no text output." }
        return result["isError"] as? Bool == true ? "MCP error: " + output : output
    }

    private func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        requestID += 1
        let result = try await request(method, params, id: requestID)
        if let error = result["error"] as? [String: Any] {
            let code = error["code"] as? Int
            throw WorkspaceError("The MCP server rejected \(method)" + (code.map { " (\($0))." } ?? "."))
        }
        guard let value = result["result"] as? [String: Any] else {
            throw WorkspaceError("The MCP server returned an invalid response.")
        }
        return value
    }

    private func request(_ method: String, _ params: [String: Any], id: Int?) async throws -> [String: Any] {
        var body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { body["id"] = id }
        var request = URLRequest(url: configuration.url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if method != "initialize" {
            request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
            if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        }

        let (bytes, response) = try await session.bytes(for: request, delegate: DisallowRedirects.shared)
        guard let response = response as? HTTPURLResponse else { throw WorkspaceError("The MCP server did not return HTTP data.") }
        guard (200..<300).contains(response.statusCode) else {
            if method == "initialize", [404, 405, 415].contains(response.statusCode) {
                throw WorkspaceError("ChatGPT plan usage requires the server’s Streamable HTTP MCP URL.")
            }
            throw WorkspaceError("The MCP server returned HTTP \(response.statusCode).")
        }
        if method == "initialize" { sessionID = response.value(forHTTPHeaderField: "Mcp-Session-Id") }
        guard let id else { return [:] }
        if response.mimeType == "text/event-stream" {
            var stream = EventStreamDecoder()
            for try await byte in bytes {
                if let event = try stream.receive(byte), let reply = Self.reply(event.data, id: id) { return reply }
            }
        } else if response.mimeType == "application/json" {
            var data = Data()
            for try await byte in bytes {
                guard data.count < 2_000_000 else { throw WorkspaceError("The MCP response is too large.") }
                data.append(byte)
            }
            if let reply = Self.reply(data, id: id) { return reply }
        }
        throw WorkspaceError("The MCP response did not include a matching result.")
    }

    private static func reply(_ data: Data, id: Int) -> [String: Any]? {
        guard let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              value["jsonrpc"] as? String == "2.0", value["id"] as? Int == id else { return nil }
        return value
    }

    deinit { session.invalidateAndCancel() }
}
