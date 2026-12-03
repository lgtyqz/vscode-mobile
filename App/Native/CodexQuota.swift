import Foundation

struct CodexQuota: Sendable {
    struct Window: Sendable, Identifiable {
        let id: String
        let name: String
        let usedPercent: Double
        let minutes: Int?
        let resetsAt: Date?

        var remainingFraction: Double { min(1, max(0, (100 - usedPercent) / 100)) }

        var title: String {
            guard let minutes, minutes > 0 else { return name }
            if minutes == 10_080 { return "\(name) weekly" }
            if minutes.isMultiple(of: 60) { return "\(name) \(minutes / 60)-hour" }
            return "\(name) \(minutes)-minute"
        }
    }

    let email: String?
    let windows: [Window]

    func currentWindows(at date: Date) -> [Window] {
        windows.filter { $0.resetsAt.map { $0 > date } ?? true }
    }
}

struct CodexDeviceCode: Decodable, Identifiable, Sendable {
    let verificationUrl: URL
    let userCode: String

    var id: String { userCode }

    var isOpenAISignIn: Bool {
        verificationUrl.scheme == "https" && verificationUrl.host == "auth.openai.com" &&
            verificationUrl.path == "/codex/device" && verificationUrl.user == nil && verificationUrl.password == nil
    }
}

struct CodexRPCBuffer {
    private var data = Data()

    mutating func append(_ chunk: Data) throws {
        guard data.count + chunk.count <= 1024 * 1024 else {
            throw WorkspaceError("Codex App Server returned an oversized message.")
        }
        data.append(chunk)
    }

    mutating func nextLine() -> Data? {
        guard let newline = data.firstIndex(of: 10) else { return nil }
        let line = data[..<newline]
        data.removeSubrange(...newline)
        return line
    }
}

@MainActor
final class CodexRPC {
    typealias Object = [String: Any]

    private let terminal = LinuxTerminal.shared
    private let id: UUID
    private var buffer = CodexRPCBuffer()
    private var replies: [Int: Object] = [:]
    private var waiting: Set<Int> = []
    private var events: [Object] = []
    private var nextID = 0
    private var failure: Error?
    private var writer: Task<Void, Error>?

    private init(id: UUID) { self.id = id }

    static func connect<T: Sendable>(in project: URL, apiKey: String? = nil,
                                    work: @escaping @MainActor @Sendable (CodexRPC) async throws -> T) async throws -> T {
        try await LinuxTerminal.shared.withCodexServer(in: project, apiKey: apiKey != nil) { id in
            let rpc = await CodexRPC(id: id)
            return try await rpc.run(apiKey: apiKey, work: work)
        }
    }

    private func run<T>(apiKey: String?, work: (CodexRPC) async throws -> T) async throws -> T {
        let reader = Task { await read() }
        defer { reader.cancel(); writer?.cancel() }
        _ = try await request("initialize", ["clientInfo": ["name": "mobile_workspace", "version": "1.0.0"],
                                             "capabilities": ["experimentalApi": true]])
        try await send(["method": "initialized"])
        if let apiKey { _ = try await request("account/login/start", ["type": "apiKey", "apiKey": apiKey]) }
        return try await work(self)
    }

    func send(_ message: Object) async throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        let previous = writer
        let task = Task { [data] in
            _ = try? await previous?.value
            try Task.checkCancellation()
            try await terminal.writeCodex(data, to: id)
        }
        writer = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func request(_ method: String, _ params: Object? = nil, timeout: Duration? = .seconds(30)) async throws -> Object {
        nextID += 1
        let requestID = nextID
        waiting.insert(requestID)
        defer { waiting.remove(requestID); replies[requestID] = nil }
        var message: Object = ["method": method, "id": requestID]
        message["params"] = params
        try await send(message)
        let deadline = timeout.map { ContinuousClock.now + $0 }
        while true {
            if let response = replies[requestID] {
                if let error = response["error"] as? Object {
                    throw WorkspaceError(error["message"] as? String ?? "Codex rejected \(method).")
                }
                return response["result"] as? Object ?? [:]
            }
            try await wait(deadline: deadline, timeout: "Codex App Server did not respond to \(method).")
        }
    }

    func nextEvent(deadline: ContinuousClock.Instant? = nil, timeout: String = "Codex App Server timed out.") async throws -> Object {
        while events.isEmpty { try await wait(deadline: deadline, timeout: timeout) }
        try Task.checkCancellation()
        return events.removeFirst()
    }

    func nextEvent(until deadline: ContinuousClock.Instant) async throws -> Object? {
        while events.isEmpty {
            if ContinuousClock.now >= deadline { return nil }
            try await wait(deadline: nil, timeout: "")
        }
        try Task.checkCancellation()
        return events.removeFirst()
    }

    private func wait(deadline: ContinuousClock.Instant?, timeout: String) async throws {
        if let failure { throw failure }
        if let deadline, ContinuousClock.now >= deadline { throw WorkspaceError(timeout) }
        try await Task.sleep(for: .milliseconds(25))
    }

    private func read() async {
        do {
            while !Task.isCancelled {
                let (data, status) = try await terminal.readCodex(id)
                try buffer.append(data)
                while let line = buffer.nextLine() {
                    guard let message = (try? JSONSerialization.jsonObject(with: line)) as? Object else { continue }
                    if message["method"] is String {
                        events.append(message)
                    } else if let requestID = message["id"] as? Int, waiting.contains(requestID) {
                        replies[requestID] = message
                    }
                }
                if let status { throw WorkspaceError("Codex App Server exited (exit \(status)).") }
                if data.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
            }
        } catch { failure = error }
    }
}

@MainActor
final class CodexQuotaClient {
    enum Action: Sendable { case connect, restore, refresh, disconnect }

    struct Account: Decodable {
        struct Identity: Decodable { let type: String; let email: String? }
        let account: Identity?
    }
    private struct Login: Decodable {
        let loginId: String
        let verificationUrl: URL
        let userCode: String
    }
    private struct RateLimits: Decodable {
        struct Bucket: Decodable {
            struct Period: Decodable {
                let usedPercent: Double
                let windowDurationMins: Int?
                let resetsAt: Date?
            }
            let limitId: String?
            let limitName: String?
            let primary: Period?
            let secondary: Period?
        }
        let rateLimits: Bucket?
        let rateLimitsByLimitId: [String: Bucket]?

        var windows: [CodexQuota.Window] {
            let primaryBucket = rateLimits.map { [$0.limitId ?? "codex": $0] } ?? [:]
            let buckets = rateLimitsByLimitId.flatMap { $0.isEmpty ? nil : $0 } ?? primaryBucket
            return buckets.keys.sorted().flatMap { id -> [CodexQuota.Window] in
                guard let bucket = buckets[id] else { return [] }
                let name = bucket.limitName ?? (id == "codex" ? "Codex" : id)
                return [("primary", bucket.primary), ("secondary", bucket.secondary)].compactMap { kind, period in
                    guard let period else { return nil }
                    return CodexQuota.Window(id: "\(id):\(kind)", name: name, usedPercent: period.usedPercent,
                                            minutes: period.windowDurationMins, resetsAt: period.resetsAt)
                }
            }
        }
    }

    private let decoder = JSONDecoder()
    private(set) var connected: Bool?
    private(set) var email: String?

    init() { decoder.dateDecodingStrategy = .secondsSince1970 }

    func run(_ action: Action, in project: URL,
             showCode: @escaping @MainActor @Sendable (CodexDeviceCode) -> Void) async throws -> CodexQuota? {
        try await CodexRPC.connect(in: project) { rpc in
            try await self.accountOperation(action, rpc: rpc, showCode: showCode)
        }
    }

    private func accountOperation(_ action: Action, rpc: CodexRPC,
                                  showCode: @MainActor (CodexDeviceCode) -> Void) async throws -> CodexQuota? {
        if action == .disconnect {
            _ = try await rpc.request("account/logout")
            connected = false
            return nil
        }

        var account: Account = try decode(await rpc.request("account/read", ["refreshToken": false]))
        if action == .connect && account.account?.type != "chatgpt" {
            let login: Login = try decode(await rpc.request("account/login/start", ["type": "chatgptDeviceCode"]))
            let code = CodexDeviceCode(verificationUrl: login.verificationUrl, userCode: login.userCode)
            guard code.isOpenAISignIn else { throw WorkspaceError("Codex returned an unexpected device sign-in address.") }
            showCode(code)
            account = try await Self.waitForDeviceSignIn(loginID: login.loginId, nextEvent: { deadline in
                try await rpc.nextEvent(until: deadline)
            }, readAccount: {
                try self.decode(await rpc.request("account/read", ["refreshToken": false], timeout: .seconds(8)))
            })
        }
        guard let identity = account.account, identity.type == "chatgpt" else {
            connected = false
            return nil
        }
        connected = true
        email = identity.email
        if action != .refresh { return nil }
        let limits: RateLimits = try decode(await rpc.request("account/rateLimits/read"))
        return CodexQuota(email: identity.email, windows: limits.windows)
    }

    static func waitForDeviceSignIn(loginID: String,
                                    nextEvent: (ContinuousClock.Instant) async throws -> CodexRPC.Object?,
                                    readAccount: () async throws -> Account) async throws -> Account {
        let deadline = ContinuousClock.now + .seconds(900)
        var nextCheck = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            let message = try await nextEvent(min(nextCheck, deadline))
            var loginError: String?
            if let message, message["method"] as? String == "account/login/completed",
               let params = message["params"] as? CodexRPC.Object,
               params["loginId"] as? String == loginID,
               let success = params["success"] as? Bool {
                if !success { loginError = params["error"] as? String ?? "Codex sign-in did not complete." }
            } else if ContinuousClock.now < nextCheck && message != nil {
                continue
            }
            // App Server can save the credentials before it finishes sending its login
            // notification. The account read also covers an interrupted browser handoff.
            do {
                let account = try await readAccount()
                if account.account?.type == "chatgpt" { return account }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Allow App Server's account setup to finish before checking again.
            }
            if let loginError { throw WorkspaceError(loginError) }
            nextCheck = ContinuousClock.now + .seconds(5)
        }
        throw WorkspaceError("Codex device sign-in expired. Connect again to get a new code.")
    }

    private func decode<T: Decodable>(_ object: CodexRPC.Object) throws -> T {
        try decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
