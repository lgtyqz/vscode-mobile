import Foundation
import XCTest
@testable import MobileWorkspace

@MainActor
private final class MockResponses: ResponsesClient {
    var requests: [[String: Any]] = []
    var outputs: [[[String: Any]]] = []
    var headers: [[String: String]] = []
    var failureCode: String?
    var error: Error?

    func stream(_ requestBody: [String: Any], key: String, onResponse: (HTTPURLResponse) -> Void,
                onText: (String) -> Void) async throws -> [String: Any] {
        requests.append(requestBody)
        if !headers.isEmpty, let response = HTTPURLResponse(url: URL(string: "https://api.openai.com/v1/responses")!,
            statusCode: 200, httpVersion: nil, headerFields: headers.removeFirst()) {
            onResponse(response)
        }
        if let error { throw error }
        guard !outputs.isEmpty else { throw WorkspaceError("Missing test response.") }
        let output = outputs.removeFirst()
        if let failureCode {
            return ["status": "failed", "error": ["code": failureCode], "output": output]
        }
        if output.isEmpty { onText("Finished.") }
        return [
            "id": "response-\(requests.count)", "status": "completed", "output": output,
            "usage": ["input_tokens": 100, "output_tokens": 25,
                      "input_tokens_details": ["cached_tokens": 20],
                      "output_tokens_details": ["reasoning_tokens": 3]]
        ]
    }
}

@MainActor
final class CodexTests: XCTestCase {
    func testDeviceSignInUsesSavedAccountWhenCompletionNotificationIsDelayed() async throws {
        var events: [CodexRPC.Object] = [["method": "account/login/completed",
                                         "params": ["loginId": "different-attempt", "success": true]]]
        var accountReads = 0
        let account = try await CodexQuotaClient.waitForDeviceSignIn(loginID: "current-attempt", nextEvent: { _ in
            events.isEmpty ? nil : events.removeFirst()
        }, readAccount: {
            accountReads += 1
            return CodexQuotaClient.Account(account: .init(type: "chatgpt", email: "fixture@example.invalid"))
        })
        XCTAssertEqual(accountReads, 1)
        XCTAssertEqual(account.account?.type, "chatgpt")
    }

    func testBundledAppServerLoadsCodexPanelCatalog() async throws {
        #if arch(arm64)
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }

        let catalog = try await CodexCLICatalog.load(in: project, apiKey: nil, includeSkills: true)
        XCTAssertFalse(catalog.models.isEmpty)
        #else
        throw XCTSkip("The bundled Linux runtime requires ARM64.")
        #endif
    }

    func testOnDeviceQuotaStreamParsesSplitMessages() throws {
        var buffer = CodexRPCBuffer()
        try buffer.append(Data(#"{"verificationUrl":"https://auth.openai"#.utf8))
        XCTAssertNil(buffer.nextLine())
        try buffer.append(Data((#".com/codex/device","userCode":"TEST-1234"}"# + "\n{}\n").utf8))
        let code = try JSONDecoder().decode(CodexDeviceCode.self, from: XCTUnwrap(buffer.nextLine()))
        XCTAssertEqual(code.userCode, "TEST-1234")
        XCTAssertTrue(code.isOpenAISignIn)
        let untrusted = CodexDeviceCode(verificationUrl: try XCTUnwrap(URL(string: "https://example.com/codex/device")), userCode: "INVALID")
        XCTAssertFalse(untrusted.isOpenAISignIn)
        XCTAssertEqual(buffer.nextLine(), Data("{}".utf8))
        XCTAssertNil(buffer.nextLine())
    }

    func testRateLimitSnapshotUpdatesAfterEachTurnAndExpires() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaultsID = "codex-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsID))
        defer {
            try? FileManager.default.removeItem(at: temp)
            defaults.removePersistentDomain(forName: defaultsID)
        }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Demo")
        try await workspace.select("Demo")
        let client = MockResponses()
        client.outputs = [[], [], []]
        client.headers = [
            ["X-RateLimit-Remaining-Requests": "59", "x-ratelimit-limit-requests": "60",
             "x-ratelimit-reset-requests": "1m5.5s", "x-ratelimit-remaining-project-tokens": "57000"],
            ["x-ratelimit-remaining-requests": "58", "x-ratelimit-reset-requests": "30s"],
            [:]
        ]
        let session = CodexSession(workspace: workspace, client: client, defaults: defaults, keyProvider: { "test" })
        session.model = .sol
        session.send("First")
        await waitUntil { !session.busy }
        let first = try XCTUnwrap(session.apiRateLimits[.sol])
        XCTAssertEqual(first.windows.map(\.remaining), [59, 57_000])
        XCTAssertEqual(first.windows.first?.limit, 60)
        XCTAssertEqual(first.windows.first?.remainingFraction, 59.0 / 60.0)
        XCTAssertNil(first.windows.last?.remainingFraction)
        XCTAssertEqual(first.windows.first?.resetsAt?.timeIntervalSince(first.reportedAt), 65.5)
        XCTAssertEqual(first.currentWindows(at: first.reportedAt.addingTimeInterval(66)).map(\.kind), [.projectTokens])

        session.send("Second")
        await waitUntil { !session.busy }
        XCTAssertEqual(session.apiRateLimits[.sol]?.windows.map(\.remaining), [58])
        XCTAssertNil(session.apiRateLimits[.astra])

        session.send("Third")
        await waitUntil { !session.busy }
        XCTAssertNil(session.apiRateLimits[.sol])
    }

    func testChatGPTUsageStatusTracksStreamedLimitAndRecovery() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaultsID = "codex-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsID))
        defer {
            try? FileManager.default.removeItem(at: temp)
            defaults.removePersistentDomain(forName: defaultsID)
        }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Demo")
        try await workspace.select("Demo")
        let tokens = ChatGPTTokens(accessToken: "fixture", refreshToken: nil, idToken: nil,
                                  scope: "chatgpt.tokens.use.direct resource.invoke",
                                  expiry: Date().addingTimeInterval(600))
        let profile = ChatGPTProfile(clientID: "fixture", subject: "fixture", email: nil, tokens: tokens)
        let client = MockResponses()
        client.outputs = [[], []]
        client.failureCode = "subscription_sharing_usage_limit_exceeded"
        let session = CodexSession(workspace: workspace, client: client, defaults: defaults,
                                   chatGPTAccount: profile, keyProvider: { nil })
        session.chatGPTModel = "fixture-model"
        session.send("First")
        await waitUntil { !session.busy }
        XCTAssertEqual(session.chatGPTUsageStatus, .limitReached)
        XCTAssertEqual(session.entries.last?.text, ChatGPTUsageStatus.limitReached.message)

        client.failureCode = nil
        session.send("Second")
        await waitUntil { !session.busy }
        XCTAssertNil(session.chatGPTUsageStatus)
        XCTAssertEqual(client.requests.count, 2)
    }

    func testOAuthCallbackMustMatchStateAndRegistration() throws {
        let redirect = URL(string: "http://127.0.0.1:38857/auth/callback")!
        let host = "urn:uuid:00000000-0000-4000-8000-000000000000"
        let attempt = try ChatGPTSignInAttempt(redirect: redirect, hostID: host, previous: nil)
        let signIn = try XCTUnwrap(URLComponents(url: attempt.authorizationURL, resolvingAgainstBaseURL: false))
        let parameters = Dictionary(uniqueKeysWithValues: (signIn.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let state = try XCTUnwrap(parameters["state"])
        XCTAssertEqual(parameters["redirect_uri"], redirect.absoluteString)
        XCTAssertEqual(parameters["client_id"], "dynamic_agent_client")
        XCTAssertEqual(parameters["code_challenge_method"], "S256")
        XCTAssertEqual(parameters["code_challenge"]?.count, 43)
        XCTAssertTrue(parameters["scope"]?.contains("chatgpt.tokens.use.direct") == true)

        func callback(_ query: String) -> URL { URL(string: redirect.absoluteString + "?" + query)! }
        XCTAssertNil(attempt.callback(callback("state=bad&code=code&client_id=oaiapp_test")))
        XCTAssertNil(attempt.callback(callback("state=\(state)&state=\(state)&code=code&client_id=oaiapp_test")))
        let accepted = try XCTUnwrap(attempt.callback(callback("state=\(state)&code=code&client_id=oaiapp_test"))).get()
        XCTAssertEqual(accepted.clientID, "oaiapp_test")
        XCTAssertThrowsError(try XCTUnwrap(attempt.callback(callback("state=\(state)&code=code"))).get())

        let existing = ChatGPTProfile(clientID: "oaiapp_saved", subject: "user", email: nil, tokens: nil)
        let returning = try ChatGPTSignInAttempt(redirect: redirect, hostID: host, previous: existing)
        let roundTrip = URLComponents(url: returning.authorizationURL, resolvingAgainstBaseURL: false)
        let returningState = try XCTUnwrap(roundTrip?.queryItems?.first { $0.name == "state" }?.value)
        XCTAssertThrowsError(try XCTUnwrap(returning.callback(callback("state=\(returningState)&code=code&client_id=other"))).get())
        XCTAssertEqual(try XCTUnwrap(returning.callback(callback("state=\(returningState)&code=code"))).get().clientID, "oaiapp_saved")
    }

    func testChatGPTIdentityRequiresSignatureAndExpectedClaims() throws {
        // Synthetic OpenAI-shaped claims signed with a disposable RSA test key.
        let keys: [[String: Any]] = [[
            "kid": "fixture", "kty": "RSA", "alg": "RS256", "use": "sig",
            "n": "sJNxEm9BX8Rn1yJztixVdXibdvqG0RwxyVNob8AfCix4DczAnUyaiS71R9H7iUUtysmux9mZhQMyIsmAhTgnItUp8SR5C36vPysKPCdVRHUHXGLG_DvbYmycQ8I7Kyl1QbepVm7k4J0gLJuqPgdOLqd12kRmSw5-uR0TRYUpIlQ3uI80Ik4t7mS_eydJuKSuGtk7eAbj0E5qhsJyH78VTdg4RJ3Th8bA2ovlq89A4k0jlqqWSjq2emK0e0rqxv7JFbWEUgo2viPNRkZfc_k1nUuaIujJyeo3svKEZkiBHKmoyPwDTp8EQuE3mrsnQaQXd-K8vp4GAIATJhUVGudthw",
            "e": "AQAB"
        ]]
        let now = Date(timeIntervalSince1970: 100)
        let header = "eyJhbGciOiJSUzI1NiIsImtpZCI6ImZpeHR1cmUifQ"
        let signature = "AQiY4IH0pIiOcKgpGbGO9hI-r49IyNT7PU3ILGdl_5SRZ_CbgsNqISJAKnEfc9-r6uC3U2Ss8zDwDm5V12Gwgtf2Wa03AyKTSEimy8jMtg96WKBypLaWxS3bCOGsX47MpTN27LJW7w7k1pgJbhgO738CsUJLhu6ohf6aP71hp1Cqi7YoSxFGY6-HeTxeCSrRfuSEHW8LrdFluNY2TGTVycZl6J7Tyhxy-6zlgYozvmEV393tmAWL8kHTk_ws9f4iIqSS3DpjzvMnxQg9khztQcWd0oqVHzygodmzEAMbbofRycSafdbuGc-MlNGZ5OUNN6PCtcBuFgQoHZTepG-qiQ"
        let token = header + ".eyJpc3MiOiJodHRwczovL2F1dGgub3BlbmFpLmNvbSIsImF1ZCI6ImNsaWVudCIsInN1YiI6InN1YmplY3QiLCJlbWFpbCI6InVzZXJAZXhhbXBsZS50ZXN0Iiwibm9uY2UiOiJub25jZSIsImV4cCI6MjAwfQ." + signature
        XCTAssertEqual(try ChatGPTAccounts.validateIdentity(token, keys: keys, clientID: "client", nonce: "nonce", now: now).subject,
                       "subject")
        XCTAssertThrowsError(try ChatGPTAccounts.validateIdentity(token, keys: keys, clientID: "other", nonce: "nonce", now: now))
        XCTAssertThrowsError(try ChatGPTAccounts.validateIdentity(token, keys: keys, clientID: "client", nonce: "other", now: now))
        XCTAssertThrowsError(try ChatGPTAccounts.validateIdentity(token, keys: keys, clientID: "client", nonce: "nonce",
                                                                  now: Date(timeIntervalSince1970: 300)))
        let tampered = header + ".eyJzdWIiOiJ0YW1wZXJlZCJ9." + signature
        XCTAssertThrowsError(try ChatGPTAccounts.validateIdentity(tampered, keys: keys, clientID: "client", nonce: "nonce", now: now))
    }

    func testChatGPTRequestsKeepBillingAndStreamingSeparate() throws {
        let plan = CodexSession.responsesBody(model: "plan-model", input: [], tools: [], authentication: .chatGPT)
        XCTAssertEqual(plan["model"] as? String, "plan-model")
        XCTAssertEqual(plan["store"] as? Bool, false)
        XCTAssertEqual(plan["stream"] as? Bool, true)
        XCTAssertNil(plan["max_output_tokens"])
        XCTAssertNil(plan["service_tier"])
        let api = CodexSession.responsesBody(model: "api-model", input: [], tools: [], authentication: .apiKey)
        XCTAssertEqual(api["max_output_tokens"] as? Int, 12_000)
        XCTAssertEqual(api["service_tier"] as? String, "default")

        var decoder = EventStreamDecoder()
        let text = ": comment\r\nevent: first\r\ndata: a\r\ndata: b\r\n\r\ndata: c\n\n"
        let events = try text.utf8.compactMap { try decoder.receive($0) }
        XCTAssertEqual(events.map(\.name), ["first", "message"])
        XCTAssertEqual(events.map { String(decoding: $0.data, as: UTF8.self) }, ["a\nb", "c"])
    }

    func testToolsApprovalModelAndUsage() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let defaultsID = "codex-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsID))
        defer { defaults.removePersistentDomain(forName: defaultsID) }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Demo")
        try await workspace.select("Demo")
        try await workspace.write("hello.txt", bytes: Data("hello".utf8), create: true, overwrite: false, expected: nil)
        let client = MockResponses()
        client.outputs = [
            [["type": "function_call", "call_id": "read", "name": "functions.read_file", "arguments": "{\"path\":\"hello.txt\"}"]],
            [["type": "function_call", "call_id": "edit", "name": "propose_edit",
              "arguments": "{\"path\":\"hello.txt\",\"old_text\":\"hello\",\"new_text\":\"world\"}"]],
            [["type": "function_call", "call_id": "terminal", "name": "run_terminal", "arguments": "{\"command\":\"touch denied.txt\"}"]],
            [["type": "web_search_call", "id": "search", "status": "completed"],
             ["type": "mcp_approval_request", "id": "approve", "server_label": "docs", "name": "find", "arguments": "{}"]],
            [["type": "mcp_call", "name": "find", "output": "Documentation"],
             ["type": "function_call", "call_id": "list", "name": "list_files", "arguments": "{}"]],
            []
        ]
        let session = CodexSession(workspace: workspace, client: client, defaults: defaults, keyProvider: { "test" })
        session.model = .luna
        session.webSearch = true
        session.effort = .extraHigh
        XCTAssertTrue(session.workspaceAccess)
        try session.addServer(label: "docs", url: "https://example.test/mcp", token: "")
        session.setServer(try XCTUnwrap(session.servers.first?.id), enabled: true)
        session.send("Use tools")
        await waitUntil { session.approval != nil }
        XCTAssertTrue(session.approval?.detail.contains("+ world") == true)
        session.decide(true)
        await waitUntil { session.approval != nil }
        XCTAssertEqual(session.approval?.title, "Run in the project terminal")
        session.decide(false)
        await waitUntil { session.approval != nil }
        XCTAssertEqual(session.approval?.title, "docs · find")
        session.decide(true)
        await waitUntil { !session.busy }
        XCTAssertEqual(client.requests.count, 6)
        XCTAssertTrue(client.requests.allSatisfy { $0["model"] as? String == "gpt-6-luna" })
        XCTAssertTrue(client.requests.allSatisfy { ($0["reasoning"] as? [String: String])?["effort"] == "xhigh" })
        XCTAssertEqual(session.usage.input, 600)
        XCTAssertEqual(session.usage.cached, 120)
        XCTAssertEqual(session.usage.output, 150)
        XCTAssertEqual(session.usage.reasoning, 18)
        XCTAssertEqual(session.usage.searches, 1)
        XCTAssertEqual(session.usage, session.total)
        let files = try await workspace.listFiles()
        XCTAssertEqual(files, ["hello.txt"])
        let result = try await workspace.read("hello.txt")
        XCTAssertEqual(String(decoding: result, as: UTF8.self), "world")
        let lastInput = client.requests.last?["input"] as? [[String: Any]] ?? []
        XCTAssertTrue(lastInput.contains { $0["call_id"] as? String == "list" && $0["output"] as? String == "hello.txt" })
        XCTAssertTrue(lastInput.contains { $0["call_id"] as? String == "read" && $0["output"] as? String == "hello" })
        XCTAssertTrue(lastInput.contains { $0["type"] as? String == "mcp_approval_response" && $0["approve"] as? Bool == true })
        XCTAssertTrue(lastInput.contains { $0["call_id"] as? String == "terminal" && $0["output"] as? String == "User denied the command." })
        let details = session.entries.compactMap(\.toolDetail)
        XCTAssertTrue(details.contains { $0.contains("\"path\":\"hello.txt\"") && $0.contains("Output\nhello") })
        XCTAssertTrue(details.contains { $0.contains("touch denied.txt") && $0.contains("User denied the command.") })
    }

    func testApprovedTerminalCommandUsesActiveProjectAndReturnsExitStatus() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let defaultsID = "codex-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsID))
        defer { defaults.removePersistentDomain(forName: defaultsID) }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Demo")
        try await workspace.select("Demo")
        let command = "npm --version && pwd\nprintf '%s\\n' 'a b $HOME'"
        let arguments = try JSONSerialization.data(withJSONObject: ["command": command])
        let client = MockResponses()
        client.outputs = [
            [["type": "function_call", "call_id": "linux", "name": "run_terminal",
              "arguments": String(decoding: arguments, as: UTF8.self)]],
            []
        ]
        var executions: [(String, URL)] = []
        let session = CodexSession(workspace: workspace, client: client, defaults: defaults, keyProvider: { "test" },
                                   runTerminal: { command, directory in
            executions.append((command, directory))
            return CommandResult(output: "shell output", status: 7)
        })
        session.send("Run a command")
        await waitUntil { session.approval != nil }
        let request = try XCTUnwrap(session.approval)
        XCTAssertEqual(request.kind, .terminal)
        XCTAssertEqual(request.detail, command)
        session.decide(true, requestID: UUID())
        XCTAssertEqual(session.approval?.id, request.id)
        XCTAssertTrue(executions.isEmpty)
        session.decide(true, requestID: request.id)
        await waitUntil { !session.busy }
        XCTAssertEqual(executions.count, 1)
        XCTAssertEqual(executions.first?.0, command)
        XCTAssertEqual(executions.first?.1, temp.appendingPathComponent("Demo", isDirectory: true))
        let input = client.requests.last?["input"] as? [[String: Any]] ?? []
        XCTAssertTrue(input.contains { $0["call_id"] as? String == "linux" && $0["output"] as? String == "Exit 7\nshell output" })
    }

    func testConversationsRestoreSeparateHistoryAndContext() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let defaultsID = "codex-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsID))
        defer { defaults.removePersistentDomain(forName: defaultsID) }
        let workspace = Workspace(projects: temp.appendingPathComponent("projects"))
        let store = CodexConversationStore(directory: temp.appendingPathComponent("sessions"))
        try await workspace.create("First")
        try await workspace.create("Second")
        try await workspace.select("First")
        try await workspace.write("note.txt", bytes: Data("project file".utf8), create: true, overwrite: false, expected: nil)
        let client = MockResponses()
        client.outputs = [[[
            "type": "message", "role": "assistant",
            "content": [["type": "output_text", "text": "First reply"]]
        ]], [], [], []]
        let session = CodexSession(workspace: workspace, client: client, defaults: defaults,
                                   conversationStore: store, keyProvider: { "account-a" })
        session.selectProject("First")
        await waitUntil { !session.loadingConversations }
        let first = try XCTUnwrap(session.conversationID)
        session.updateContext(notes: "First session notes", attachments: ["note.txt"])
        session.send("First conversation")
        await waitUntil { !session.busy }

        session.newConversation()
        let second = try XCTUnwrap(session.conversationID)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(session.entries.isEmpty)
        XCTAssertTrue(session.attachments.isEmpty)
        session.send("Second conversation")
        await waitUntil { !session.busy }
        let secondInput = try XCTUnwrap(client.requests[1]["input"] as? [[String: Any]])
        XCTAssertEqual(secondInput.compactMap { $0["content"] as? String }, ["Second conversation"])

        session.selectConversation(first)
        XCTAssertEqual(session.contextNotes, "First session notes")
        XCTAssertEqual(session.attachments, ["note.txt"])
        session.renameConversation(first, title: "Working notes")
        session.updateContext(notes: "Updated session notes", attachments: ["note.txt"])
        session.send("Continue it")
        await waitUntil { !session.busy }
        let resumedInput = try XCTUnwrap(client.requests[2]["input"] as? [[String: Any]])
            .compactMap { $0["content"] as? String }.joined(separator: "\n")
        XCTAssertTrue(resumedInput.contains("Updated session notes"))
        XCTAssertTrue(resumedInput.contains("First conversation"))
        XCTAssertTrue(resumedInput.contains("project file"))
        XCTAssertFalse(resumedInput.contains("First session notes"))
        XCTAssertFalse(resumedInput.contains("Second conversation"))

        try await workspace.select("Second")
        session.selectProject("Second")
        await waitUntil { !session.loadingConversations }
        XCTAssertTrue(session.entries.isEmpty)
        XCTAssertTrue(session.contextNotes.isEmpty)
        try await workspace.select("First")
        let restarted = CodexSession(workspace: workspace, client: client, defaults: defaults, conversationStore: store,
                                     keyProvider: { "account-a" })
        restarted.selectProject("First")
        await waitUntil { !restarted.loadingConversations }
        XCTAssertEqual(restarted.conversationID, first)
        XCTAssertEqual(restarted.conversationTitle, "Working notes")
        XCTAssertEqual(restarted.contextNotes, "Updated session notes")
        XCTAssertEqual(restarted.attachments, ["note.txt"])
        XCTAssertEqual(restarted.entries.filter { $0.kind == .you }.map(\.text), ["First conversation", "Continue it"])
        XCTAssertEqual(Set(restarted.conversations.map(\.id)), [first, second])
        restarted.send("After reopening")
        await waitUntil { !restarted.busy }
        let reopenedInput = try XCTUnwrap(client.requests[3]["input"] as? [[String: Any]])
        XCTAssertTrue(reopenedInput.contains { ($0["content"] as? String)?.contains("Continue it") == true })
        XCTAssertTrue(reopenedInput.contains {
            ($0["content"] as? [[String: Any]])?.first?["text"] as? String == "First reply"
        })

        let differentKey = CodexSession(workspace: workspace, defaults: defaults, conversationStore: store,
                                        keyProvider: { "account-b" })
        differentKey.selectProject("First")
        await waitUntil { !differentKey.loadingConversations }
        XCTAssertTrue(differentKey.entries.isEmpty)
        XCTAssertTrue(differentKey.contextNotes.isEmpty)
    }

    func testTurnContinuesPastTwelveToolRounds() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let defaultsID = "codex-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsID))
        defer { defaults.removePersistentDomain(forName: defaultsID) }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Demo")
        try await workspace.select("Demo")
        let client = MockResponses()
        let rounds = 25
        client.outputs = (1...rounds).map { round in
            [["type": "function_call", "call_id": "list-\(round)", "name": "list_files", "arguments": "{}"]]
        }
        client.outputs.append([])
        let session = CodexSession(workspace: workspace, client: client, defaults: defaults, keyProvider: { "test" })
        session.send("Run multiple workspace checks")
        await waitUntil { !session.busy }
        XCTAssertEqual(client.requests.count, rounds + 1)
        XCTAssertTrue(session.entries.contains { $0.kind == .assistant && $0.text == "Finished." })
        XCTAssertFalse(session.entries.contains { $0.kind == .error })
        let input = client.requests.last?["input"] as? [[String: Any]] ?? []
        XCTAssertEqual(input.filter { $0["type"] as? String == "function_call_output" }.count, rounds)
    }

    func testCancelledApprovalAndErrorUsage() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let defaultsID = "codex-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsID))
        defer { defaults.removePersistentDomain(forName: defaultsID) }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Demo")
        try await workspace.select("Demo")
        let client = MockResponses()
        client.outputs = [
            [["type": "function_call", "call_id": "terminal", "name": "run_terminal", "arguments": "{\"command\":\"touch cancelled.txt\"}"]]
        ]
        let session = CodexSession(workspace: workspace, client: client, defaults: defaults, keyProvider: { "test" })
        session.send("Tool")
        await waitUntil { session.approval != nil }
        session.stop()
        await waitUntil { !session.busy }
        let files = try await workspace.listFiles()
        XCTAssertEqual(files, [])
        XCTAssertEqual(client.requests.count, 1)
        client.error = WorkspaceError("Invalid API key")
        session.send("Retry")
        await waitUntil { !session.busy }
        XCTAssertTrue(session.usage.partial)
        XCTAssertEqual(session.entries.last?.text, "Invalid API key")
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        for _ in 0..<250 {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for Codex")
    }
}
