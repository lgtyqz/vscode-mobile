import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

@main
struct MobileWorkspaceApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup { WorkspaceScreen(model: model) }
    }
}

private struct BrowserView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

private struct WorkspaceScreen: View {
    @ObservedObject var model: AppModel
    @State private var showLocalPreview = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { model.panel = .projects } label: {
                    Label(model.project ?? "Projects", systemImage: "folder")
                        .font(.system(.subheadline, weight: .semibold))
                        .lineLimit(1)
                }
                .accessibilityIdentifier("projects")
                .keyboardShortcut("o", modifiers: [.command, .shift])
                Spacer(minLength: 0)
                Button { model.command("workbench.action.showCommands") } label: {
                    Image(systemName: "command").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Command Palette")
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                if model.terminalID != nil {
                    Button { showLocalPreview = true } label: {
                        Image(systemName: "safari").frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Preview Local Server")
                    }
                }
                Button { model.command("workbench.action.files.save") } label: {
                    Image(systemName: "square.and.arrow.down").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Save File")
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!model.ready || model.project == nil)
                Button { model.panel = .settings } label: {
                    Image(systemName: "gearshape").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Settings")
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 15)
            .frame(minHeight: 44)
            .background(Color(uiColor: .secondarySystemBackground))
            Divider()
            ZStack {
                BrowserView(webView: model.webView)
                if let failure = model.startupFailure {
                    Text(failure).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemBackground))
                } else if !model.ready {
                    ProgressView("Loading editor")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemBackground))
                }
            }
            Divider()
            HStack(spacing: 0) {
                item("Files", "doc.on.doc", shortcut: "e") { model.command("explorer") }
                item("Search", "magnifyingglass", shortcut: "f") { model.command("search") }
                item("Git", "point.topleft.down.to.point.bottomright.curvepath", shortcut: "g") { model.panel = .git }
                item("Terminal", "terminal", shortcut: "t") { model.command("mobile.terminal") }
                item("Codex", "wand.and.stars", shortcut: "k") { model.panel = .codex }
                item("Extensions", "square.grid.2x2", shortcut: "x", requiresProject: false) { model.command("extensions") }
            }
            .padding(.horizontal, 5)
            .background(Color(uiColor: .secondarySystemBackground))
        }
        .tint(Color(red: 0.43, green: 0.71, blue: 1))
        .preferredColorScheme(.dark)
        .task { await model.start() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            model.applicationBecameActive()
        }
        .fullScreenCover(isPresented: $showLocalPreview) { LocalServerPreview() }
        .sheet(item: $model.panel) { panel in
            switch panel {
            case .projects: ProjectPanel(model: model)
            case .git: SourceControlPanel(model: model)
            case .codex: CodexPanel(model: model, session: model.codex)
            case .settings: SettingsPanel(model: model, session: model.codex)
            }
        }
        .alert("Mobile Workspace", isPresented: Binding(
            get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }
        )) {
            Button("OK") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
    }

    private func item(_ text: String, _ icon: String, shortcut: KeyEquivalent,
                      requiresProject: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17))
                Text(text).font(.system(size: 10, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.frame(maxWidth: .infinity, minHeight: 47)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: [.command, .shift])
        .disabled(requiresProject ? model.project == nil : !model.ready)
    }
}

private struct LocalServerPreview: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("terminal.previewPort") private var port = "5173"
    @FocusState private var editingPort: Bool
    @StateObject private var browser = LocalServerBrowser()

    private var url: URL? {
        guard let number = UInt16(port), number > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(number)")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("127.0.0.1:").foregroundStyle(.secondary)
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                        .focused($editingPort)
                        .accessibilityLabel("Local server port")
                    Button("Load", action: load).disabled(url == nil)
                }.padding(12)
                Divider()
                if let error = browser.error {
                    Text(error)
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    BrowserView(webView: browser.webView)
                }
            }
            .navigationTitle("Local Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let url else { return }
        editingPort = false
        browser.load(url)
    }
}

@MainActor
private final class LocalServerBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    let webView = WKWebView()
    @Published private(set) var error: String?
    private var loading: WKNavigation?

    override init() {
        super.init()
        webView.navigationDelegate = self
    }

    func load(_ url: URL) {
        error = nil
        loading = webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === loading, (error as NSError).code != NSURLErrorCancelled else { return }
        self.error = error.localizedDescription
    }
}

private struct ProjectPanel: View {
    @ObservedObject var model: AppModel
    @State private var mode: Mode = .new
    @State private var name = ""
    @State private var url = ""
    @State private var importing = false

    enum Mode: String, CaseIterable, Identifiable {
        case new = "New Project", clone = "Clone"
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("On My iPhone") {
                    if model.projects.isEmpty { Text("No projects yet.").foregroundStyle(.secondary) }
                    ForEach(model.projects, id: \.self) { project in
                        Button { Task { await model.chooseProject(project) } } label: {
                            HStack {
                                Label(project, systemImage: "folder")
                                Spacer()
                                if project == model.project { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Button { importing = true } label: { Label("Import Folder", systemImage: "square.and.arrow.down") }
                }
                Section {
                    Picker("Action", selection: $mode) {
                        ForEach(Mode.allCases) { option in Text(option.rawValue).tag(option) }
                    }.pickerStyle(.segmented)
                    if mode == .clone {
                        TextField("HTTPS repository URL", text: $url)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    TextField("Project name", text: $name).autocorrectionDisabled()
                    Button(mode == .new ? "Create Project" : "Clone Repository") {
                        let project = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            if mode == .new { await model.createProject(project) }
                            else { await model.cloneProject(url.trimmingCharacters(in: .whitespacesAndNewlines), name: project) }
                        }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (mode == .clone && url.isEmpty))
                }
                if model.busy { ProgressView() }
            }.disabled(model.busy)
                .navigationTitle("Projects")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { model.panel = nil } } }
                .task { await model.reloadProjects() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): Task { await model.importProject(url) }
            case .failure(let error): model.failure = error.localizedDescription
            }
        }
    }
}

private struct SourceControlPanel: View {
    @ObservedObject var model: AppModel
    @State private var message = ""

    var body: some View {
        NavigationStack {
            List {
                if model.gitStatusCode != 0 {
                    Section {
                        Text(model.gitStatus).foregroundStyle(.secondary)
                        Button("Initialize Repository") { Task { await model.git(["init"]) } }
                    }
                } else {
                    Section("Changes") {
                        let lines = model.gitStatus.split(separator: "\n").map(String.init)
                        if lines.isEmpty { Text("Working tree clean.").foregroundStyle(.secondary) }
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            let path = String(line.dropFirst(3))
                            let staged = line.first != " " && line.first != "?"
                            HStack {
                                Text(line.prefix(2)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                Button(path) { Task { await model.showDiff(path, staged: staged) } }
                                    .lineLimit(2)
                                Spacer()
                                Button { Task { await model.git(["add", "--", path]) } } label: {
                                    Image(systemName: "plus").accessibilityLabel("Stage \(path)")
                                }
                            }.buttonStyle(.borderless)
                        }
                        if !lines.isEmpty {
                            Button("Stage All") { Task { await model.git(["add", "-A"]) } }
                        }
                    }
                    Section("Commit") {
                        TextField("Commit message", text: $message)
                        Button("Commit Staged Changes") {
                            Task {
                                await model.git(["commit", "-m", message])
                                if model.failure == nil { message = "" }
                            }
                        }.disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Section("Remote") {
                        HStack {
                            ForEach(["fetch", "pull", "push"], id: \.self) { command in
                                Button(command.capitalized) { Task { await model.git([command]) } }
                            }.buttonStyle(.bordered)
                        }
                    }
                }
                if !model.gitPushOutput.isEmpty {
                    Section("Push Output") {
                        Text(model.gitPushOutput)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if !model.gitDiff.isEmpty {
                    Section("Diff") {
                        ScrollView(.horizontal) {
                            Text(model.gitDiff).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
                if model.busy { ProgressView() }
            }.disabled(model.busy)
                .navigationTitle("Source Control").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { model.panel = nil } }
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await model.refreshGit() } } label: { Image(systemName: "arrow.clockwise").accessibilityLabel("Refresh") }
                    }
                }.task { await model.refreshGit() }
        }.presentationDetents([.medium, .large])
    }
}

private struct CodexPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: CodexSession
    @State private var prompt = ""
    @FocusState private var promptFocused: Bool
    @State private var showSessions = false
    @State private var showContext = false
    @State private var showSettings = false
    @State private var showCredentials = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Button { showSessions = true } label: {
                        HStack(spacing: 6) {
                            Text(session.conversationTitle).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                    }
                    .accessibilityLabel("Sessions, \(session.conversationTitle)")
                    .accessibilityIdentifier("codex-sessions")
                    Spacer()
                    Button { showContext = true } label: {
                        Label(session.attachments.isEmpty ? "Context" : "Context (\(session.attachments.count))",
                              systemImage: "paperclip")
                    }
                    .accessibilityIdentifier("codex-context")
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .disabled(session.busy || session.loadingConversations)
                HStack {
                    if session.authentication == .chatGPT {
                        if session.chatGPTModels.isEmpty {
                            Text(session.loadingModels ? "Loading models…" : "ChatGPT models").foregroundStyle(.secondary)
                        } else {
                            Picker("Model", selection: $session.chatGPTModel) {
                                ForEach(session.chatGPTModels) { option in Text(option.displayName).tag(option.slug) }
                            }.labelsHidden().disabled(session.busy)
                        }
                    } else {
                        Picker("Model", selection: $session.model) {
                            ForEach(CodingModel.allCases) { option in Text(option.title).tag(option) }
                        }.labelsHidden().disabled(session.busy)
                    }
                    Spacer()
                    Menu {
                        Toggle("Read Workspace Files", isOn: $session.workspaceAccess)
                        Toggle("Web Search", isOn: $session.webSearch)
                        ForEach(session.servers) { server in
                            Toggle(server.label, isOn: Binding(get: { server.enabled }, set: { session.setServer(server.id, enabled: $0) }))
                        }
                        Button("Settings") { showSettings = true }
                    } label: { Label("Tools", systemImage: "slider.horizontal.3") }
                        .disabled(session.busy)
                }.padding(.horizontal, 12).frame(minHeight: 44)
                Picker("Reasoning effort", selection: $session.effort) {
                    ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                        Text(effort.title).tag(effort)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(session.busy)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                if session.authentication == .chatGPT && session.canUseChatGPTPlan {
                    HStack {
                        Text("Using ChatGPT plan")
                        Spacer()
                        Link("Manage usage", destination: ChatGPTAccounts.usageURL)
                    }.font(.caption).padding(.horizontal, 14).padding(.bottom, 6)
                }
                if let accessError = session.modelAccessError {
                    Text(accessError).font(.caption).foregroundStyle(.orange)
                        .padding(.horizontal, 12).padding(.bottom, 6)
                }
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let error = session.conversationError {
                                Text(error).foregroundStyle(.orange)
                            }
                            if session.loadingConversations {
                                ProgressView("Loading sessions")
                            } else if !session.canSend && !session.authenticating && !session.loadingModels {
                                if session.authentication == .chatGPT, session.canUseChatGPTPlan {
                                    Button("Reload ChatGPT Models") { Task { await session.loadChatGPTModels() } }
                                } else {
                                    Button("Set Up Codex") { showCredentials = true }.buttonStyle(.borderedProminent)
                                }
                            } else if session.entries.isEmpty {
                                Text("Ask about this project or request an edit.").foregroundStyle(.secondary)
                            }
                            if session.authentication == .chatGPT, let error = session.chatGPTError {
                                Text(error).foregroundStyle(.orange)
                            }
                            ForEach(session.entries) { entry in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(entry.kind.rawValue).font(.caption.weight(.semibold))
                                        .foregroundStyle(entry.kind == .error ? Color.orange : Color.secondary)
                                    Text(entry.text).textSelection(.enabled)
                                    ForEach(entry.sources, id: \.self) { url in
                                        Link(url.host ?? url.absoluteString, destination: url).font(.caption)
                                    }
                                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 9))
                            }
                            if session.busy && session.approval == nil { ProgressView().controlSize(.small) }
                            Color.clear.frame(height: 1).id("codex-end")
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: session.entries.last?.text) { _ in scroll.scrollTo("codex-end", anchor: .bottom) }
                    .onChange(of: session.conversationID) { _ in scroll.scrollTo("codex-end", anchor: .bottom) }
                }
                if let request = session.approval, request.kind == .standard { approval(request) }
                Divider()
                DisclosureGroup {
                    usage("This turn", session.usage)
                    usage("All requests in this app", session.total)
                    if session.authentication == .chatGPT {
                        Link("Manage ChatGPT usage", destination: ChatGPTAccounts.usageURL).font(.caption)
                    }
                } label: { Text("Usage").font(.subheadline.weight(.medium)).accessibilityIdentifier("codex-usage") }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                Divider()
                HStack(alignment: .bottom) {
                    TextField("Ask Codex", text: $prompt, axis: .vertical)
                        .lineLimit(1...4).accessibilityIdentifier("codex-prompt")
                        .focused($promptFocused)
                    Button {
                        if session.busy { session.stop() }
                        else { session.send(prompt); prompt = "" }
                    } label: {
                        Image(systemName: session.busy ? "stop.circle.fill" : "arrow.up.circle.fill")
                            .font(.title2).accessibilityLabel(session.busy ? "Stop" : "Send")
                    }.disabled(!session.busy && (!session.canSend || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }.padding(12).background(Color(uiColor: .secondarySystemBackground))
            }.navigationTitle("Codex").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { model.panel = nil } }
                    ToolbarItem(placement: .primaryAction) {
                        Button { session.newConversation() } label: {
                            Image(systemName: "square.and.pencil").accessibilityLabel("New chat")
                        }
                        .disabled(session.busy || session.loadingConversations)
                    }
                }
        }.onChange(of: session.conversationID) { _ in
            prompt = ""
            promptFocused = false
        }.onChange(of: session.approval?.id) { _ in
            if session.approval?.kind == .terminal { promptFocused = false }
        }.sheet(item: terminalApproval) { request in
            terminalApprovalSheet(request)
        }.sheet(isPresented: $showSessions) { CodexSessionsPanel(session: session) }
            .sheet(isPresented: $showContext) { CodexContextPanel(session: session) }
            .sheet(isPresented: $showSettings) { SettingsPanel(model: model, session: session, nested: true) }
            .sheet(isPresented: $showCredentials) {
                NavigationStack {
                    CredentialsPanel(model: model, session: session)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showCredentials = false }
                            }
                        }
                }
            }
            .task(id: session.authentication) {
                if session.authentication == .chatGPT, session.chatGPTModels.isEmpty {
                    await session.loadChatGPTModels()
                }
            }
    }

    private var terminalApproval: Binding<CodexApproval?> {
        // The session owns pending requests. Approve and Deny resolve them explicitly.
        Binding(get: {
            guard let request = session.approval, request.kind == .terminal else { return nil }
            return request
        }, set: { _ in })
    }

    private func terminalApprovalSheet(_ request: CodexApproval) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.title).font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                Text(verbatim: request.detail)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .accessibilityIdentifier("codex-terminal-command")
            }
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 9))
            approvalButtons(for: request)
        }
        .padding(20)
        .presentationDetents([.large])
        .interactiveDismissDisabled()
    }

    private func approvalButtons(for request: CodexApproval) -> some View {
        HStack {
            Button("Deny", role: .destructive) { session.decide(false, requestID: request.id) }.buttonStyle(.bordered)
            Button("Approve") { session.decide(true, requestID: request.id) }.buttonStyle(.borderedProminent)
        }
    }

    private func approval(_ request: CodexApproval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(request.title).font(.subheadline.bold())
            ScrollView([.horizontal, .vertical]) {
                Text(request.detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 150)
            approvalButtons(for: request)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground))
    }

    private func usage(_ title: String, _ counts: CodexUsage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
            Text("Input \(counts.input) · Cached \(counts.cached) · Output \(counts.output) · Reasoning \(counts.reasoning)")
            if session.authentication == .apiKey {
                Text("Web searches \(counts.searches) · Est. $\(counts.estimatedUSD, specifier: "%.4f")\(counts.partial ? " · Partial" : "")")
            } else {
                Text("Web searches \(counts.searches)\(counts.partial ? " · Partial" : "")")
            }
        }.font(.caption2).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
}

private struct CodexSessionsPanel: View {
    @ObservedObject var session: CodexSession
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: CodexConversation?
    @State private var deleting: CodexConversation?
    @State private var proposedTitle = ""
    @State private var showRename = false
    @State private var showDelete = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(session.conversations.sorted { $0.updatedAt > $1.updatedAt }) { conversation in
                    Button {
                        session.selectConversation(conversation.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(conversation.displayTitle).foregroundStyle(.primary)
                                Text(conversation.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if conversation.id == session.conversationID {
                                Image(systemName: "checkmark").accessibilityLabel("Current session")
                            }
                        }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("Rename") {
                            renaming = conversation
                            proposedTitle = conversation.displayTitle
                            showRename = true
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Delete") {
                            deleting = conversation
                            showDelete = true
                        }.tint(.red)
                    }
                }
            }
            .navigationTitle("Sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("New chat") {
                        session.newConversation()
                        dismiss()
                    }
                }
            }
            .alert("Rename session", isPresented: $showRename, presenting: renaming) { conversation in
                TextField("Name", text: $proposedTitle)
                Button("Save") { session.renameConversation(conversation.id, title: proposedTitle) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Delete session?", isPresented: $showDelete, presenting: deleting) { conversation in
                Button("Delete", role: .destructive) { session.deleteConversation(conversation.id) }
                Button("Cancel", role: .cancel) {}
            } message: { conversation in
                Text(conversation.displayTitle)
            }
        }
    }
}

private struct CodexContextPanel: View {
    @ObservedObject var session: CodexSession
    @Environment(\.dismiss) private var dismiss
    @State private var files: [String] = []
    @State private var query = ""
    @State private var failure: String?
    @State private var notes: String
    @State private var selected: Set<String>

    init(session: CodexSession) {
        self.session = session
        _notes = State(initialValue: session.contextNotes)
        _selected = State(initialValue: session.attachments)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextEditor(text: $notes)
                        .frame(minHeight: 110)
                        .accessibilityLabel("Session notes")
                } header: {
                    Text("Session notes")
                } footer: {
                    Text("Codex receives these notes with each request in this session.")
                }
                Section("Attached files") {
                    let paths = Set(files).union(selected).sorted()
                    if let failure { Text(failure).foregroundStyle(.secondary) }
                    else if paths.isEmpty { Text("No text files available.").foregroundStyle(.secondary) }
                    ForEach(paths.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { path in
                        Toggle(path, isOn: Binding(get: { selected.contains(path) }, set: {
                            if $0 { selected.insert(path) } else { selected.remove(path) }
                        }))
                    }
                }
            }.searchable(text: $query).navigationTitle("Context")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            session.updateContext(notes: notes, attachments: selected)
                            dismiss()
                        }
                    }
                }
                .task {
                    do { files = try await session.availableFiles() }
                    catch { failure = error.localizedDescription }
                }
        }
    }
}

private struct SettingsPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: CodexSession
    var nested = false
    @Environment(\.dismiss) private var dismiss
    @State private var mcpLabel = ""
    @State private var mcpURL = ""
    @State private var mcpToken = ""
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                NavigationLink {
                    CredentialsPanel(model: model, session: session)
                } label: {
                    Label("Credentials", systemImage: "key")
                }
                Section("MCP Servers") {
                    ForEach(session.servers) { server in
                        Toggle(isOn: Binding(get: { server.enabled }, set: { session.setServer(server.id, enabled: $0) })) {
                            Text(server.label)
                            Text(server.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                        }.disabled(session.busy)
                    }.onDelete { indexes in
                        let ids = indexes.map { session.servers[$0].id }
                        attempt("Server removed.") { for id in ids { try session.removeServer(id) } }
                    }
                    TextField("Server label", text: $mcpLabel).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("HTTPS server URL", text: $mcpURL).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Bearer token (optional)", text: $mcpToken)
                    Button("Add Server") {
                        attempt("Server added. Enable it to expose its tools to Codex.") {
                            try session.addServer(label: mcpLabel, url: mcpURL, token: mcpToken)
                            mcpLabel = ""; mcpURL = ""; mcpToken = ""
                        }
                    }.disabled(mcpLabel.isEmpty || mcpURL.isEmpty || session.busy)
                    Text("With ChatGPT plan billing, the device connects to Streamable HTTP MCP servers. With API key billing, OpenAI connects to the server.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let notice { Text(notice).font(.footnote) }
            }.navigationTitle("Settings")
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { if nested { dismiss() } else { model.panel = nil } }
                } }
        }
    }

    private func attempt(_ success: String, _ action: () throws -> Void) {
        do { try action(); notice = success }
        catch { notice = error.localizedDescription }
    }
}

private struct CredentialsPanel: View {
    let model: AppModel
    @ObservedObject var session: CodexSession
    @State private var apiKey = ""
    @State private var pushURL: URL?
    @State private var useRepositoryCredential = false
    @State private var gitHost = "github.com"
    @State private var gitUser = ""
    @State private var gitToken = ""
    @State private var savedGitUsername: String?
    @State private var notice: String?

    var body: some View {
        let host = try? GitCredential.Host(gitHost)
        Form {
            Section("Codex Billing") {
                Picker("Use", selection: Binding(
                    get: { session.authentication }, set: { session.useAuthentication($0) }
                )) {
                    ForEach(CodexAuthentication.allCases) { method in Text(method.rawValue).tag(method) }
                }.disabled(session.busy || session.authenticating)
            }
            Section {
                if let account = session.chatGPTAccount, account.tokens != nil {
                    Label(account.email ?? "Connected account", systemImage: "person.crop.circle")
                }
                if !session.canUseChatGPTPlan {
                    Button("Continue with ChatGPT") { model.signInWithChatGPT() }
                        .disabled(session.busy || session.authenticating)
                }
                if session.authenticating { ProgressView("Updating ChatGPT session…") }
                if session.chatGPTAccount?.tokens != nil {
                    Button("Sign Out of ChatGPT", role: .destructive) {
                        Task { await session.signOutOfChatGPT() }
                    }.disabled(session.busy || session.authenticating)
                }
                if let error = session.chatGPTError { Text(error).foregroundStyle(.orange) }
                Link("Manage ChatGPT Usage", destination: ChatGPTAccounts.usageURL)
            } header: {
                Text("ChatGPT")
            } footer: {
                Text("Use your ChatGPT plan for eligible Codex requests.")
            }
            Section("OpenAI API") {
                SecureField(session.hasKey ? "Replace saved project key" : "Personal project key", text: $apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(session.hasKey ? "Replace Key" : "Save Key") {
                    attempt("OpenAI key saved.") { try session.setKey(apiKey); apiKey = "" }
                }.disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if session.hasKey {
                    Button("Remove OpenAI Key", role: .destructive) {
                        attempt("OpenAI key removed.") { try session.setKey(""); apiKey = "" }
                    }
                }
                Link("OpenAI API keys", destination: URL(string: "https://platform.openai.com/api-keys")!)
            }
            Section {
                if let pushURL {
                    Picker("Credential to edit", selection: $useRepositoryCredential) {
                        Text("Host").tag(false)
                        Text("This repository").tag(true)
                    }
                    if useRepositoryCredential {
                        Text((pushURL.host ?? "") + pushURL.path).font(.caption)
                    }
                }
                if !useRepositoryCredential {
                    TextField("Git host", text: $gitHost).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                if let savedGitUsername { Text("Saved for \(savedGitUsername)").foregroundStyle(.secondary) }
                TextField("Username", text: $gitUser).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Personal access token", text: $gitToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(savedGitUsername == nil ? "Save Git Credentials" : "Replace Git Credentials") {
                    attempt("Git credentials saved.") {
                        let username = gitUser.trimmingCharacters(in: .whitespacesAndNewlines)
                        let token = gitToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        let credential = GitCredential(username: username, token: token)
                        if useRepositoryCredential, let account = pushURL.flatMap(GitCredential.repositoryAccount) {
                            try credential.save(account: account)
                        } else {
                            try credential.save(for: GitCredential.Host(gitHost))
                        }
                        savedGitUsername = username
                        gitToken = ""
                    }
                }.disabled(gitUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           gitToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if savedGitUsername != nil, useRepositoryCredential || host != nil {
                    Button("Remove Git Credentials", role: .destructive) {
                        attempt("Git credentials removed.") {
                            if useRepositoryCredential, let account = pushURL.flatMap(GitCredential.repositoryAccount) {
                                try Secrets.save("", key: account)
                            } else if let host {
                                try GitCredential.remove(for: host)
                            }
                            savedGitUsername = nil
                            gitUser = ""
                            gitToken = ""
                        }
                    }
                }
            } header: {
                Text("Git HTTPS")
            } footer: {
                Text(useRepositoryCredential ? "These credentials take precedence for this repository." : "The app reuses these credentials for repositories on this host.")
            }
            if let notice { Text(notice).font(.footnote) }
        }
        .navigationTitle("Credentials")
        .alert("You’re using your ChatGPT plan", isPresented: $session.showPlanWelcome) {
            Button("Got It", role: .cancel) {}
        } message: {
            Text("Eligible Codex requests use your ChatGPT plan. Manage usage in your ChatGPT settings.")
        }
        .task(id: model.project) {
            let result = try? await model.workspace.git(["remote", "get-url", "--push", "origin"])
            guard !Task.isCancelled else { return }
            pushURL = result.flatMap { $0.status == 0 ? try? httpsURL($0.output) : nil }
            useRepositoryCredential = pushURL.flatMap { GitCredential.repository(for: $0) } != nil
            loadGitCredentials(for: host)
        }
        .onChange(of: useRepositoryCredential) { _ in loadGitCredentials(for: host) }
        .onChange(of: host?.address) { _ in
            loadGitCredentials(for: host)
            notice = nil
        }
    }

    private func loadGitCredentials(for host: GitCredential.Host?) {
        if useRepositoryCredential, let url = pushURL {
            savedGitUsername = GitCredential.repository(for: url)?.username
        } else {
            savedGitUsername = host.flatMap { GitCredential.shared(for: $0)?.username }
        }
        gitUser = savedGitUsername ?? ""
        gitToken = ""
    }

    private func attempt(_ success: String, _ action: () throws -> Void) {
        do { try action(); notice = success }
        catch { notice = error.localizedDescription }
    }
}
