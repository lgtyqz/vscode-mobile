import Foundation
import Network

final class BundleServer {
    private let queue = DispatchQueue(label: "workbench.assets")
    private let listener: NWListener
    private let directory: URL
    private let route = UUID().uuidString.lowercased()
    private let port: UInt16 = 38857
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var authorizationCallback: ((URL) -> Bool)?

    var authorizationRedirect: URL { URL(string: "http://127.0.0.1:\(port)/auth/callback")! }

    func setAuthorizationCallback(_ handler: ((URL) -> Bool)?) {
        queue.async { self.authorizationCallback = handler }
    }

    init(directory: URL) throws {
        self.directory = directory
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: parameters)
    }

    func start(_ ready: @escaping (Result<URL, Error>) -> Void) {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                ready(.success(URL(string: "http://127.0.0.1:\(self.port)/\(self.route)/index.html")!))
            case .failed(let error):
                ready(.failure(error))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let id = ObjectIdentifier(connection)
            self.connections[id] = connection
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .cancelled, .failed: self?.connections.removeValue(forKey: id)
                default: break
                }
            }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
            self.queue.asyncAfter(deadline: .now() + 20) { [weak connection] in connection?.cancel() }
        }
        listener.start(queue: queue)
    }

    private func receive(_ connection: NWConnection, _ accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            let request = accumulated + (data ?? Data())
            if request.count > 16_384 {
                self.respond(connection, status: "431 Request Header Fields Too Large")
            } else if let end = request.range(of: Data([13, 10, 13, 10])) {
                self.serve(connection, header: String(decoding: request[..<end.lowerBound], as: UTF8.self))
            } else if done {
                connection.cancel()
            } else {
                self.receive(connection, request)
            }
        }
    }

    private func serve(_ connection: NWConnection, header: String) {
        let lines = header.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        let expectedHost = "host: 127.0.0.1:\(port)"
        guard first.count == 3, first[0] == "GET" || first[0] == "HEAD",
              lines.dropFirst().contains(where: { $0.lowercased() == expectedHost }) else {
            respond(connection, status: "404 Not Found")
            return
        }
        if first[0] == "GET", first[1].hasPrefix("/auth/callback?"),
           let callback = URL(string: "http://127.0.0.1:\(port)\(first[1])") {
            if authorizationCallback?(callback) == true {
                authorizationCallback = nil
                respond(connection, status: "200 OK", data: Data("Return to Mobile Workspace to finish ChatGPT sign-in.".utf8), sensitive: true)
            } else {
                respond(connection, status: "400 Bad Request", data: Data("This sign-in request is no longer valid.".utf8), sensitive: true)
            }
            return
        }
        guard let raw = first[1].split(separator: "?", maxSplits: 1).first,
              let path = raw.removingPercentEncoding, path.hasPrefix("/\(route)/") else {
            respond(connection, status: "404 Not Found")
            return
        }
        let asset = String(path.dropFirst(route.count + 2))
        let components = asset.split(separator: "/")
        guard !components.isEmpty, !asset.contains("\\"), !asset.utf8.contains(0),
              !components.contains("."), !components.contains("..") else {
            respond(connection, status: "404 Not Found")
            return
        }
        let location = directory.appendingPathComponent(asset).resolvingSymlinksInPath()
        guard location.path.hasPrefix(directory.resolvingSymlinksInPath().path + "/"),
              let data = try? Data(contentsOf: location, options: .mappedIfSafe) else {
            respond(connection, status: "404 Not Found")
            return
        }
        let mime: [String: String] = [
            "js": "text/javascript", "mjs": "text/javascript", "html": "text/html; charset=utf-8",
            "css": "text/css", "json": "application/json", "svg": "image/svg+xml", "png": "image/png",
            "ttf": "font/ttf", "woff2": "font/woff2", "wasm": "application/wasm", "txt": "text/plain",
            "mp3": "audio/mpeg"
        ]
        // The pinned upstream worker iframe contains one script with this CSP hash.
        let workerScript = "out/vs/workbench/services/extensions/worker/webWorkerExtensionHostIframe.html"
        let scriptHash = asset == workerScript ? " 'sha256-xM2KVDKIoeb8vVxk4ezEUsxdTZh5wFnKO3YmFhy9tkk='" : ""
        respond(connection, status: "200 OK", data: data, mime: mime[location.pathExtension] ?? "application/octet-stream",
                headOnly: first[0] == "HEAD", scriptHash: scriptHash, extensionHost: asset == workerScript)
    }

    private func respond(_ connection: NWConnection, status: String, data: Data = Data(),
                         mime: String = "text/plain", headOnly: Bool = false, scriptHash: String = "",
                         extensionHost: Bool = false, sensitive: Bool = false) {
        let gallery = "https://open-vsx.org https://openvsx.eclipsecontent.org"
        let connections = extensionHost ? "https: wss:" : gallery
        let policy = "default-src 'none'; script-src 'self' 'unsafe-eval' blob:\(scriptHash); style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; font-src 'self' data: \(gallery); connect-src 'self' blob: \(connections); worker-src 'self' blob:; frame-src 'self' blob:; media-src 'self' blob:; frame-ancestors 'self'; object-src 'none'; base-uri 'none'"
        let privateHeaders = sensitive ? "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n" : ""
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(data.count)\r\nContent-Type: \(mime)\r\nConnection: close\r\n\(privateHeaders)X-Content-Type-Options: nosniff\r\nContent-Security-Policy: \(policy)\r\n\r\n"
        let response = Data(header.utf8) + (headOnly ? Data() : data)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    deinit {
        listener.cancel()
    }
}
