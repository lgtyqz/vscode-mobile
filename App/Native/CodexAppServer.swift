import Foundation

struct CodexCLIModel: Identifiable, Sendable {
    struct Tier: Identifiable, Sendable {
        let id: String
        let title: String
    }
    let id: String
    let title: String
    let efforts: [ReasoningEffort]
    let defaultEffort: ReasoningEffort?
    let isDefault: Bool
    let tiers: [Tier]

    init?(_ model: CodexRPC.Object) {
        guard model["hidden"] as? Bool != true, let id = model["model"] as? String,
              let title = model["displayName"] as? String else { return nil }
        self.id = id
        self.title = title
        efforts = (model["supportedReasoningEfforts"] as? [CodexRPC.Object] ?? []).compactMap {
            ($0["reasoningEffort"] as? String).flatMap(ReasoningEffort.init(rawValue:))
        }
        defaultEffort = (model["defaultReasoningEffort"] as? String).flatMap(ReasoningEffort.init(rawValue:))
        isDefault = model["isDefault"] as? Bool == true
        tiers = (model["serviceTiers"] as? [CodexRPC.Object] ?? []).compactMap { tier in
            guard let id = tier["id"] as? String, let name = tier["name"] as? String else { return nil }
            return Tier(id: id, title: name)
        }
    }
}

struct CodexCLISkill: Identifiable, Sendable {
    let id: String
    let name: String
    let description: String

    init?(_ skill: CodexRPC.Object) {
        guard skill["enabled"] as? Bool == true, let path = skill["path"] as? String,
              let name = skill["name"] as? String else { return nil }
        id = path
        self.name = name
        description = skill["shortDescription"] as? String ?? skill["description"] as? String ?? ""
    }
}

struct CodexCLIQuestion: Identifiable {
    struct Option: Identifiable {
        let label: String
        let description: String
        var id: String { label }
    }
    let id: String
    let title: String
    let text: String
    let options: [Option]
    let allowsOther: Bool
    let secret: Bool

    init?(_ question: CodexRPC.Object) {
        guard let id = question["id"] as? String, let text = question["question"] as? String else { return nil }
        self.id = id
        self.text = text
        title = question["header"] as? String ?? "Codex"
        options = (question["options"] as? [CodexRPC.Object] ?? []).compactMap { option in
            guard let label = option["label"] as? String else { return nil }
            return Option(label: label, description: option["description"] as? String ?? "")
        }
        allowsOther = question["isOther"] as? Bool == true
        secret = question["isSecret"] as? Bool == true
    }
}

struct CodexCLICatalog: Sendable {
    var models: [CodexCLIModel] = []
    var skills: [CodexCLISkill] = []

    @MainActor
    static func load(in project: URL, apiKey: String?, includeSkills: Bool) async throws -> Self {
        try await CodexRPC.connect(in: project, apiKey: apiKey) { rpc in
            var catalog = Self()
            var cursor: String?
            repeat {
                let params = cursor.map { ["cursor": $0] } ?? [:]
                let result = try await rpc.request("model/list", params)
                catalog.models += (result["data"] as? [CodexRPC.Object] ?? []).compactMap(CodexCLIModel.init)
                cursor = result["nextCursor"] as? String
            } while cursor != nil
            if includeSkills, let result = try? await rpc.request("skills/list", ["cwds": ["/workspace"]]) {
                let groups = result["data"] as? [CodexRPC.Object] ?? []
                var paths = Set<String>()
                catalog.skills = groups.flatMap { group in
                    (group["skills"] as? [CodexRPC.Object] ?? []).compactMap(CodexCLISkill.init)
                }.filter { paths.insert($0.id).inserted }
            }
            return catalog
        }
    }
}

@MainActor
final class CodexAppServerTurn {
    enum Action {
        case prompt(String), compact, review(String)

        var usesReviewMode: Bool {
            if case .review = self { return true }
            return false
        }
    }

    private(set) var rpc: CodexRPC?
    private(set) var threadID: String?
    private(set) var activeTurn: String?
    var canSteer: Bool { rpc != nil && threadID != nil && activeTurn != nil }

    static func threadOptions(_ web: Bool, access: Bool = true) -> CodexRPC.Object {
        // ios-linuxkit lacks the filesystem isolation required by the CLI's Linux sandbox.
        // The client provides project tools and approves side effects separately.
        ["cwd": access ? "/workspace" : "/root", "sandbox": "read-only", "approvalPolicy": "on-request",
         "config": ["web_search": web ? "live" : "disabled", "features.shell_tool": false,
                    "features.apply_patch_freeform": false]]
    }

    func run(in project: URL, apiKey: String?, action: Action, existingThread: String?,
             model: String?, effort: ReasoningEffort, serviceTier: String?, plan: Bool, web: Bool, access: Bool, skill: CodexCLISkill?,
             tools: [CodexRPC.Object], threadCreated: @escaping @MainActor (String) -> Void,
             handle: @escaping @MainActor (CodexRPC.Object, CodexRPC) async throws -> Void) async throws {
        try await CodexRPC.connect(in: project, apiKey: apiKey) { rpc in
            self.rpc = rpc
            defer { self.activeTurn = nil; self.rpc = nil }
            var options = Self.threadOptions(web, access: access)
            options["model"] = model
            let thread: CodexRPC.Object
            if let existingThread {
                options["threadId"] = existingThread
                options["excludeTurns"] = true
                thread = try await rpc.request("thread/resume", options)
            } else {
                options["environments"] = [String]()
                options["dynamicTools"] = tools
                thread = try await rpc.request("thread/start", options)
            }
            guard let threadID = (thread["thread"] as? CodexRPC.Object)?["id"] as? String else {
                throw WorkspaceError("Codex App Server did not return a thread ID.")
            }
            self.threadID = threadID
            switch action {
            case .prompt(let text):
                var input: [CodexRPC.Object] = [["type": "text", "text": text]]
                if let skill { input.append(["type": "skill", "name": skill.name, "path": skill.id]) }
                var params: CodexRPC.Object = ["threadId": threadID, "input": input, "effort": effort.rawValue,
                                              "cwd": access ? "/workspace" : "/root",
                                              "environments": [String]()]
                params["model"] = model
                params["serviceTierForTurn"] = serviceTier
                if let resolvedModel = model ?? (thread["model"] as? String) {
                    params["collaborationMode"] = ["mode": plan ? "plan" : "default",
                                                   "settings": ["model": resolvedModel, "reasoning_effort": effort.rawValue]]
                }
                let result = try await rpc.request("turn/start", params)
                self.activeTurn = (result["turn"] as? CodexRPC.Object)?["id"] as? String
            case .compact:
                _ = try await rpc.request("thread/compact/start", ["threadId": threadID])
            case .review(let diff):
                let result = try await rpc.request("review/start", ["threadId": threadID, "delivery": "inline",
                    "target": ["type": "custom", "instructions": "Review the supplied working-tree changes. Report actionable findings with file locations and severity.\n\n\(diff)"]])
                self.activeTurn = (result["turn"] as? CodexRPC.Object)?["id"] as? String
            }
            threadCreated(threadID)

            while true {
                let message = try await rpc.nextEvent()
                let method = message["method"] as? String
                let params = message["params"] as? CodexRPC.Object ?? [:]
                let turn = params["turn"] as? CodexRPC.Object
                if params["threadId"] as? String == threadID && method == "turn/started" {
                    self.activeTurn = turn?["id"] as? String ?? self.activeTurn
                }
                try await handle(message, rpc)
                guard params["threadId"] as? String == threadID, method == "turn/completed",
                      self.activeTurn == nil || turn?["id"] as? String == self.activeTurn else { continue }
                switch turn?["status"] as? String {
                case "failed":
                    let error = turn?["error"] as? CodexRPC.Object
                    throw WorkspaceError(error?["message"] as? String ?? "The Codex turn failed.")
                case "interrupted": throw CancellationError()
                default: return
                }
            }
        }
    }

    func steer(_ text: String) async throws {
        guard let rpc, let threadID, let activeTurn else { throw WorkspaceError("There is no active Codex turn.") }
        _ = try await rpc.request("turn/steer", ["threadId": threadID, "expectedTurnId": activeTurn,
                                                 "input": [["type": "text", "text": text]]])
    }

    func interrupt() async throws {
        guard let rpc, let threadID, let activeTurn else { throw CancellationError() }
        _ = try await rpc.request("turn/interrupt", ["threadId": threadID, "turnId": activeTurn], timeout: .seconds(5))
    }
}
