import Foundation
import SafariServices
import SwiftUI
@preconcurrency import WebKit

@MainActor
final class AppModel: NSObject, ObservableObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, @preconcurrency SFSafariViewControllerDelegate {
    enum Panel: String, Identifiable {
        case projects, git, codex, settings
        var id: String { rawValue }
    }

    @Published var panel: Panel?
    @Published var project: String?
    @Published var projects: [String] = []
    @Published var ready = false
    @Published var busy = false
    @Published var failure: String?
    @Published var startupFailure: String?
    @Published var gitStatus = ""
    @Published private(set) var gitReview: WorkingTreeReview?
    @Published var gitPushOutput = ""
    @Published var gitStatusCode: Int32 = 0
    let workspace: Workspace
    let codex: CodexSession
    let webView: WKWebView
    private var server: BundleServer?
    private var appURL: URL?
    private var watchTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private let linuxTerminal = LinuxTerminal.shared
    private let terminalActivity: TerminalBackgroundActivity
    @Published private(set) var terminalID: UUID?
    private var terminalClientID: UUID?
    private var terminalStartup: Task<Void, Error>?
    private var switchingProject = false
    private var signInBrowser: SFSafariViewController?
    private var codexDeviceBrowser: SFSafariViewController?
    private var signInTimeout: Task<Void, Never>?
    private var signInID: UUID?

    override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        workspace = Workspace(projects: docs.appendingPathComponent("Workspaces"))
        let activity = TerminalBackgroundActivity()
        terminalActivity = activity
        codex = CodexSession(workspace: workspace,
                             conversationStore: CodexConversationStore(directory: support.appendingPathComponent("Codex")),
                             runTerminal: { command, project in
                                 let id = UUID()
                                 activity.begin(id)
                                 defer { activity.end(id) }
                                 return try await LinuxTerminal.shared.run(command, in: project)
                             })
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.configuration.userContentController.addScriptMessageHandler(WeakScriptHandler(self), contentWorld: .page, name: "workspace")
        webView.navigationDelegate = self
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 30 / 255, green: 30 / 255, blue: 30 / 255, alpha: 1)
        codex.onChangeWorkspace = { [weak self] in await self?.publishChanges() }
    }

    func applicationBecameActive() {
        terminalActivity.renew()
    }

    func openCodexDeviceSignIn(_ code: CodexDeviceCode) {
        let window = webView.window ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard codexDeviceBrowser == nil, let root = window?.rootViewController else { return }
        let browser = SFSafariViewController(url: code.verificationUrl)
        browser.delegate = self
        codexDeviceBrowser = browser
        var presenter = root
        while let next = presenter.presentedViewController { presenter = next }
        presenter.present(browser, animated: true)
    }

    func closeCodexDeviceSignIn() {
        codexDeviceBrowser?.dismiss(animated: true)
        codexDeviceBrowser = nil
    }

    func signInWithChatGPT() {
        let window = webView.window ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard signInID == nil, let server, appURL != nil, let root = window?.rootViewController else {
            codex.chatGPTError = "Open the workbench before starting ChatGPT sign-in."
            return
        }
        do {
            let attempt = try codex.beginChatGPTSignIn(redirect: server.authorizationRedirect)
            let id = UUID()
            signInID = id
            let browser = SFSafariViewController(url: attempt.authorizationURL)
            browser.delegate = self
            signInBrowser = browser
            server.setAuthorizationCallback { [weak self] callback in
                guard let result = attempt.callback(callback) else { return false }
                Task { @MainActor in
                    guard let self, self.signInID == id else { return }
                    self.closeSignInBrowser()
                    await self.codex.completeChatGPTSignIn(attempt, result: result)
                }
                return true
            }
            var presenter = root
            while let next = presenter.presentedViewController { presenter = next }
            presenter.present(browser, animated: true)
            signInTimeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                guard !Task.isCancelled, let self, self.signInID == id else { return }
                self.closeSignInBrowser()
                self.codex.cancelChatGPTSignIn("ChatGPT sign-in timed out. Try again.")
            }
        } catch {
            codex.chatGPTError = error.localizedDescription
        }
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        if codexDeviceBrowser === controller {
            codexDeviceBrowser = nil
            return
        }
        guard signInBrowser === controller else { return }
        closeSignInBrowser()
        codex.cancelChatGPTSignIn()
    }

    private func closeSignInBrowser() {
        server?.setAuthorizationCallback(nil)
        signInID = nil
        signInTimeout?.cancel()
        signInTimeout = nil
        signInBrowser?.dismiss(animated: true)
        signInBrowser = nil
    }

    func start() async {
        guard server == nil else { return }
        do {
            projects = try await workspace.names()
            if let current = UserDefaults.standard.string(forKey: "project"), projects.contains(current) {
                try await workspace.select(current)
                project = current
                codex.selectProject(current)
            }
            guard let assets = Bundle.main.url(forResource: "Workbench", withExtension: nil),
                  FileManager.default.fileExists(atPath: assets.appendingPathComponent("index.html").path) else {
                throw WorkspaceError("The bundled Code - OSS workbench is missing. Run scripts/build-workbench.sh before building.")
            }
            let server = try BundleServer(directory: assets)
            self.server = server
            server.start { [weak self] result in
                Task { @MainActor in
                    switch result {
                    case .success(let url):
                        self?.appURL = url
                        self?.loadProject()
                        if self?.project == nil { self?.panel = .projects }
                    case .failure(let error): self?.startupFailure = error.localizedDescription
                    }
                }
            }
            watchTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    await self?.publishChanges()
                }
            }
        } catch {
            startupFailure = error.localizedDescription
        }
    }

    private func loadProject() {
        guard let appURL, var parts = URLComponents(url: appURL, resolvingAgainstBaseURL: false) else { return }
        if let project { parts.queryItems = [URLQueryItem(name: "project", value: project)] }
        ready = false
        terminalClientID = nil
        startupFailure = nil
        startupTask?.cancel()
        startupTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled, let self, !self.ready else { return }
            self.startupFailure = "Code - OSS did not finish starting. Try reopening the app."
        }
        if let url = parts.url { webView.load(URLRequest(url: url)) }
    }

    func chooseProject(_ name: String) async {
        guard name != project else { panel = nil; return }
        await perform {
            self.switchingProject = true
            defer { self.switchingProject = false }
            if self.ready {
                let success = try await self.webView.callAsyncJavaScript(
                    "return await mobileCommand('workbench.action.files.saveAll');", arguments: [:],
                    contentWorld: .page
                )
                if success as? Bool == false { throw WorkspaceError("Resolve open file changes before switching projects.") }
            }
            self.codex.stop()
            try await self.workspace.select(name)
            self.codex.selectProject(name)
            await self.linuxTerminal.cancelCommand()
            await self.closeTerminal()
            self.project = name
            self.gitPushOutput = ""
            self.gitReview = nil
            UserDefaults.standard.set(name, forKey: "project")
            self.panel = nil
            self.loadProject()
        }
    }

    func reloadProjects() async {
        do { projects = try await workspace.names() } catch { failure = error.localizedDescription }
    }

    func createProject(_ name: String) async {
        await perform { try await self.workspace.create(name) }
        await reloadProjects()
        if projects.contains(name), failure == nil { await chooseProject(name) }
    }

    func importProject(_ url: URL) async {
        var name: String?
        await perform { name = try await self.workspace.importFolder(url) }
        await reloadProjects()
        if let name { await chooseProject(name) }
    }

    func cloneProject(_ url: String, name: String) async {
        await perform { try await self.workspace.clone(url, name: name) }
        await reloadProjects()
        if projects.contains(name), failure == nil { await chooseProject(name) }
    }

    func command(_ command: String, filePath: String? = nil) {
        Task {
            guard ready else { return }
            do {
                _ = try await webView.callAsyncJavaScript("await mobileCommand(action, file); return true;",
                         arguments: ["action": command, "file": filePath as Any? ?? NSNull()], contentWorld: .page)
                if command == "search" || command == "workbench.action.showCommands" {
                    // The workbench has finished laying out the input. Focus it directly from WebKit's user script.
                    // Return a value for the async Swift bridge, including when the field is no longer visible.
                    _ = try await webView.evaluateJavaScript("mobileFocusInput(\(command == "search")); true;", contentWorld: .page)
                }
            } catch { failure = error.localizedDescription }
        }
    }

    func refreshGit() async {
        let activeProject = project
        do {
            let review = try await workspace.workingTreeReview()
            let result = try await workspace.git(["status", "--short"])
            guard project == activeProject else { return }
            gitReview = review
            gitStatusCode = result.status
            gitStatus = result.output
        } catch {
            guard project == activeProject else { return }
            gitReview = nil
            gitStatusCode = 1
            gitStatus = error.localizedDescription
        }
    }

    func git(_ args: [String]) async {
        await perform {
            if args.first == "push" {
                self.gitPushOutput = ""
                do {
                    self.gitPushOutput = try await self.workspace.git(args).output
                } catch {
                    self.gitPushOutput = error.localizedDescription
                }
                return
            }
            let result = try await self.workspace.git(args)
            guard result.status == 0 else { throw WorkspaceError(result.output) }
        }
        await refreshGit()
        await publishChanges()
    }

    func showDiff(_ change: WorkingTreeReview.Change? = nil) async {
        guard ready, let review = gitReview, let project else { return }
        let changes = (change.map { [$0] } ?? review.changes).filter(\.canCompare)
        guard !changes.isEmpty else { return }
        let files: [[String: String]] = changes.map { change in
            var entry = ["label": "/\(project)/\(change.path)"]
            if let original = change.original { entry["original"] = "/\(project)/\(original)" }
            if let modified = change.modified { entry["modified"] = "/\(project)/\(modified)" }
            return entry
        }
        panel = nil
        do {
            _ = try await webView.callAsyncJavaScript("return await mobileReview(revision, files, all);",
                arguments: ["revision": review.revision as Any? ?? NSNull(), "files": files, "all": change == nil], contentWorld: .page)
        } catch { failure = error.localizedDescription }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try await operation() } catch { failure = error.localizedDescription }
    }

    func publishChanges() async {
        guard ready else { return }
        let changes = await workspace.changes()
        if changes.isEmpty { return }
        _ = try? await webView.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent('iphone-files', {detail: changes}));",
            arguments: ["changes": changes], contentWorld: .page
        )
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.webView === webView,
              let appURL, let document = message.frameInfo.request.url,
              document.host == appURL.host, document.port == appURL.port, document.path == appURL.path,
              URLComponents(url: document, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == project,
              let payload = message.body as? [String: Any], let action = payload["action"] as? String else {
            replyHandler(nil, "Unrecognized workbench frame.")
            return
        }
        Task {
            do {
                let result = try await receive(action, payload)
                replyHandler(["value": result], nil)
            } catch {
                let code = (error as? WorkspaceError)?.code ?? "unknown"
                replyHandler(["error": error.localizedDescription, "code": code], nil)
            }
        }
    }

    private func receive(_ action: String, _ args: [String: Any]) async throws -> Any {
        switch action {
        case "ready":
            ready = true
            startupTask?.cancel()
            startupFailure = nil
            if terminalID != nil && terminalClientID == nil { command("mobile.terminal") }
            return NSNull()
        case "projects", "sourceControl", "codex":
            panel = action == "sourceControl" ? .git : Panel(rawValue: action)
            return NSNull()
        case "terminalStart", "terminalRead", "terminalWrite", "terminalResize", "terminalClose":
            return try await terminalRequest(action, args)
        case "readEditorClipboard":
            return UIPasteboard.general.string ?? ""
        case "writeEditorClipboard":
            UIPasteboard.general.string = try arg(args, "text")
            return NSNull()
        case "watch":
            try await workspace.watch(try arg(args, "id"), try arg(args, "path"))
            return NSNull()
        case "unwatch":
            await workspace.unwatch(try arg(args, "id"))
            return NSNull()
        case "fileSearch":
            return try await workspace.findFiles(try arg(args, "query"), limit: min(args["limit"] as? Int ?? 500, 5000))
        case "textSearch":
            return try await workspace.search(try arg(args, "query"),
                regex: args["regex"] as? Bool ?? false, caseSensitive: args["caseSensitive"] as? Bool ?? false,
                wordMatch: args["wordMatch"] as? Bool ?? false,
                limit: min(args["limit"] as? Int ?? 500, 5000), nativePaths: true)
        case "committedFileStat", "committedFileRead":
            let path = try await workspace.path(try arg(args, "path"))
            let metadataOnly = action == "committedFileStat"
            let file = try await workspace.committedFile(path, revision: try arg(args, "revision"), metadataOnly: metadataOnly)
            if metadataOnly { return ["type": 1, "ctime": 0, "mtime": 0, "size": file.size] }
            return file.data.base64EncodedString()
        default: break
        }
        let path = try await workspace.path(try arg(args, "path"))
        switch action {
        case "stat": return try await workspace.stat(path)
        case "readdir": return try await workspace.directory(path).map { [$0.0, $0.1] as [Any] }
        case "read":
            let data = try await workspace.read(path)
            return ["data": data.base64EncodedString(), "version": await workspace.version(data)]
        case "write":
            guard let bytes = Data(base64Encoded: try arg(args, "data")) else { throw WorkspaceError("Invalid file data.") }
            try await workspace.write(path, bytes: bytes, create: args["create"] as? Bool ?? false,
                                      overwrite: args["overwrite"] as? Bool ?? false, expected: args["expected"] as? String)
            await publishChanges()
            return await workspace.version(bytes)
        case "mkdir": try await workspace.mkdir(path)
        case "delete": try await workspace.delete(path, recursive: args["recursive"] as? Bool ?? false)
        case "rename":
            let to = try await workspace.path(try arg(args, "to"))
            try await workspace.move(path, to: to, overwrite: args["overwrite"] as? Bool ?? false)
        default: throw WorkspaceError("Unsupported workbench operation.", "denied")
        }
        await publishChanges()
        return NSNull()
    }

    private func terminalRequest(_ action: String, _ args: [String: Any]) async throws -> Any {
        guard let client = UUID(uuidString: try arg(args, "id")) else { throw WorkspaceError("Invalid terminal session.") }
        func dimensions() throws -> (UInt16, UInt16) {
            guard let columns = args["columns"] as? Int, (1...1024).contains(columns),
                  let rows = args["rows"] as? Int, (1...1024).contains(rows) else {
                throw WorkspaceError("Invalid terminal dimensions.")
            }
            return (UInt16(columns), UInt16(rows))
        }
        if action == "terminalStart" {
            guard ready, !switchingProject, let project else { throw WorkspaceError("Open a project to start its Linux terminal.") }
            guard terminalClientID == nil else { throw WorkspaceError("The Linux terminal is already open.") }
            let (columns, rows) = try dimensions()
            terminalClientID = client
            let reattaching = terminalID != nil
            let id = terminalID ?? UUID()
            if !reattaching {
                terminalID = id
                terminalActivity.begin(id)
                terminalStartup = Task { [workspace, linuxTerminal] in
                    let directory = try await workspace.terminalDirectory(for: project)
                    try Task.checkCancellation()
                    try await linuxTerminal.start(id, project: directory, columns: columns, rows: rows)
                }
            }
            do {
                try await terminalStartup?.value
                guard terminalClientID == client else {
                    throw WorkspaceError("The terminal view changed.")
                }
                if reattaching { try await linuxTerminal.resize(id, columns: columns, rows: rows) }
            } catch {
                if terminalClientID == client { await closeTerminal() }
                throw error
            }
            return NSNull()
        }
        // A reloaded workbench gets a new client ID for the same native shell.
        guard terminalClientID == client, let id = terminalID else {
            throw WorkspaceError("The Linux terminal session has ended.", "missing")
        }
        switch action {
        case "terminalRead":
            let result = try await linuxTerminal.read(id)
            var reply: [String: Any] = ["data": result.data]
            if let exitCode = result.exitCode {
                if terminalClientID == client { await closeTerminal() }
                reply["exitCode"] = exitCode
            }
            return reply
        case "terminalWrite":
            let encoded = try arg(args, "data")
            guard encoded.utf8.count <= 10924,
                  let data = Data(base64Encoded: encoded), data.count <= 8192 else {
                throw WorkspaceError("Invalid terminal input.")
            }
            return try await linuxTerminal.write(id, data: data)
        case "terminalResize":
            let (columns, rows) = try dimensions()
            try await linuxTerminal.resize(id, columns: columns, rows: rows)
        case "terminalClose":
            await closeTerminal()
        default:
            throw WorkspaceError("Unsupported terminal operation.")
        }
        return NSNull()
    }

    private func closeTerminal() async {
        guard let id = terminalID else { return }
        terminalID = nil
        terminalClientID = nil
        terminalStartup?.cancel()
        terminalStartup = nil
        await linuxTerminal.close(id)
        terminalActivity.end(id)
    }

    private func arg(_ arguments: [String: Any], _ key: String) throws -> String {
        guard let value = arguments[key] as? String else { throw WorkspaceError("Missing \(key).") }
        return value
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let appURL else { return .cancel }
        if url.host == appURL.host, url.port == appURL.port,
           url.path.hasPrefix(appURL.deletingLastPathComponent().path + "/") { return .allow }
        if action.navigationType == .linkActivated, url.scheme == "https" { await UIApplication.shared.open(url) }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { startupFailure = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadProject() }
}

@MainActor
private final class TerminalBackgroundActivity {
    private var operations: Set<UUID> = []
    private var task: UIBackgroundTaskIdentifier = .invalid

    func begin(_ id: UUID) {
        if operations.insert(id).inserted && operations.count == 1 { requestTime() }
    }

    func end(_ id: UUID) {
        operations.remove(id)
        if operations.isEmpty { releaseTime() }
    }

    func renew() {
        releaseTime()
        if !operations.isEmpty { requestTime() }
    }

    private func requestTime() {
        task = UIApplication.shared.beginBackgroundTask(withName: "Linux Terminal") { [weak self] in
            // Release the assertion on expiration. The guest can resume when iOS runs the app again.
            self?.releaseTime()
        }
    }

    private func releaseTime() {
        guard task != .invalid else { return }
        let previous = task
        task = .invalid
        UIApplication.shared.endBackgroundTask(previous)
    }
}

private final class WeakScriptHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: AppModel?
    init(_ target: AppModel) { self.target = target }
    @MainActor
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let target else { replyHandler(nil, "Workspace closed."); return }
        target.userContentController(userContentController, didReceive: message, replyHandler: replyHandler)
    }
}
