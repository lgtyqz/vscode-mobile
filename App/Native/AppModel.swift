import Foundation
import SafariServices
import SwiftUI
@preconcurrency import WebKit

@MainActor
final class AppModel: NSObject, ObservableObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, @preconcurrency SFSafariViewControllerDelegate {
    enum Panel: String, Identifiable {
        case projects, terminal, git, codex, settings
        var id: String { rawValue }
    }

    @Published var panel: Panel?
    @Published var project: String?
    @Published var projects: [String] = []
    @Published var ready = false
    @Published var busy = false
    @Published var failure: String?
    @Published var startupFailure: String?
    @Published var terminalLines: [String] = []
    @Published var terminalHistory: [String] = []
    @Published var gitStatus = ""
    @Published var gitDiff = ""
    @Published var gitPushOutput = ""
    @Published var gitStatusCode: Int32 = 0
    let workspace: Workspace
    let codex: CodexSession
    let webView: WKWebView
    private var server: BundleServer?
    private var appURL: URL?
    private var watchTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var signInBrowser: SFSafariViewController?
    private var signInTimeout: Task<Void, Never>?
    private var signInID: UUID?

    override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        workspace = Workspace(projects: docs.appendingPathComponent("Workspaces"))
        codex = CodexSession(workspace: workspace)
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
            if self.ready {
                let success = try await self.webView.callAsyncJavaScript(
                    "return await mobileCommand('workbench.action.files.saveAll');", arguments: [:],
                    contentWorld: .page
                )
                if success as? Bool == false { throw WorkspaceError("Resolve open file changes before switching projects.") }
            }
            try await self.workspace.select(name)
            self.codex.reset()
            self.project = name
            self.terminalLines = []
            self.terminalHistory = []
            self.gitPushOutput = ""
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
                _ = try await webView.callAsyncJavaScript("return await mobileCommand(action, file);",
                         arguments: ["action": command, "file": filePath as Any? ?? NSNull()], contentWorld: .page)
            } catch { failure = error.localizedDescription }
        }
    }

    func terminal(_ line: String) async {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        terminalHistory.append(text)
        if text == "clear" { terminalLines = []; return }
        terminalLines.append("$ " + text)
        busy = true
        defer { busy = false }
        do {
            let result = try await workspace.terminal(text)
            if !result.output.isEmpty { terminalLines.append(result.output) }
        } catch {
            terminalLines.append(error.localizedDescription)
        }
        if terminalLines.count > 300 { terminalLines.removeFirst(terminalLines.count - 300) }
        await publishChanges()
    }

    func refreshGit() async {
        do {
            let result = try await workspace.git(["status", "--short"])
            gitStatusCode = result.status
            gitStatus = result.output
        } catch {
            gitStatusCode = 1
            gitStatus = error.localizedDescription
        }
    }

    func git(_ args: [String]) async {
        gitDiff = ""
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

    func showDiff(_ path: String, staged: Bool) async {
        do {
            let result = try await workspace.git(["diff"] + (staged ? ["--staged"] : []) + ["--", path])
            gitDiff = result.output.isEmpty ? "No diff. Untracked files can be opened in the editor." : result.output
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
            return NSNull()
        case "projects", "terminal", "sourceControl", "codex":
            panel = action == "sourceControl" ? .git : Panel(rawValue: action)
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
