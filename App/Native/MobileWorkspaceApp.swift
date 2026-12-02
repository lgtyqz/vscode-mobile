import SwiftUI
import UniformTypeIdentifiers
import WebKit

@main
struct MobileWorkspaceApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup { WorkspaceScreen(model: model) }
    }
}

private struct WorkbenchView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

private struct WorkspaceScreen: View {
    @ObservedObject var model: AppModel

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
                WorkbenchView(webView: model.webView)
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
                item("Terminal", "terminal", shortcut: "t") { model.panel = .terminal }
                item("Codex", "wand.and.stars", shortcut: "k") { model.panel = .codex }
            }
            .padding(.horizontal, 5)
            .background(Color(uiColor: .secondarySystemBackground))
        }
        .tint(Color(red: 0.43, green: 0.71, blue: 1))
        .preferredColorScheme(.dark)
        .task { await model.start() }
        .sheet(item: $model.panel) { panel in
            switch panel {
            case .projects: ProjectPanel(model: model)
            case .terminal: TerminalPanel(model: model)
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

    private func item(_ text: String, _ icon: String, shortcut: KeyEquivalent, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17))
                Text(text).font(.system(size: 10, weight: .medium))
            }.frame(maxWidth: .infinity, minHeight: 47)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: [.command, .shift])
        .disabled(model.project == nil)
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

private struct TerminalPanel: View {
    @ObservedObject var model: AppModel
    @State private var input = ""
    @State private var historyIndex: Int?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            if model.terminalLines.isEmpty { Text("Type help to see available commands.").foregroundStyle(.secondary) }
                            ForEach(Array(model.terminalLines.enumerated()), id: \.offset) { _, line in Text(line).textSelection(.enabled) }
                            if model.busy { ProgressView().controlSize(.small) }
                            Color.clear.frame(height: 1).id("terminal-end")
                        }.font(.system(.footnote, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(15)
                    }
                    .onChange(of: model.terminalLines) { _ in scroll.scrollTo("terminal-end", anchor: .bottom) }
                }
                Divider()
                HStack(spacing: 10) {
                    Text("$").foregroundStyle(.secondary)
                    TextField("Command", text: $input)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
                        .submitLabel(.return).onSubmit(run).accessibilityIdentifier("terminal-command")
                    Button { history(-1) } label: { Image(systemName: "chevron.up").accessibilityLabel("Previous command") }
                    Button { history(1) } label: { Image(systemName: "chevron.down").accessibilityLabel("Next command") }
                    Button(action: run) { Image(systemName: "return").accessibilityLabel("Run command") }.disabled(model.busy)
                }.buttonStyle(.borderless).font(.system(.body, design: .monospaced))
                    .padding(12).background(Color(uiColor: .secondarySystemBackground))
            }.navigationTitle("Terminal").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { model.panel = nil } } }
        }.presentationDetents([.medium, .large])
    }

    private func run() {
        guard !model.busy, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let line = input
        input = ""
        historyIndex = nil
        Task { await model.terminal(line) }
    }

    private func history(_ offset: Int) {
        let commands = model.terminalHistory
        guard !commands.isEmpty else { return }
        let index = min(commands.count, max(0, (historyIndex ?? commands.count) + offset))
        historyIndex = index
        input = index < commands.count ? commands[index] : ""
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
                            Button("Stage All") { Task { await model.git(["add", "."]) } }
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
    @State private var showFiles = false
    @State private var showSettings = false
    @State private var showCredentials = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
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
                            if !session.canSend && !session.authenticating && !session.loadingModels {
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
                    }.onChange(of: session.entries.last?.text) { _ in scroll.scrollTo("codex-end", anchor: .bottom) }
                }
                if let request = session.approval { approval(request) }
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
                    Button { showFiles = true } label: {
                        Image(systemName: "paperclip").accessibilityLabel("Attach files (\(session.attachments.count))")
                    }.disabled(session.busy)
                    if !session.attachments.isEmpty { Text("\(session.attachments.count)").font(.caption) }
                    TextField("Ask Codex", text: $prompt, axis: .vertical)
                        .lineLimit(1...4).accessibilityIdentifier("codex-prompt")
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
                        Button { session.reset() } label: { Image(systemName: "square.and.pencil").accessibilityLabel("New chat") }
                            .disabled(session.busy)
                    }
                }
        }.sheet(isPresented: $showFiles) { AttachmentsPanel(session: session) }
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

    private func approval(_ request: CodexApproval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(request.title).font(.subheadline.bold())
            ScrollView([.horizontal, .vertical]) {
                Text(request.detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 150)
            HStack {
                Button("Deny", role: .destructive) { session.decide(false) }.buttonStyle(.bordered)
                Button("Approve") { session.decide(true) }.buttonStyle(.borderedProminent)
            }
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

private struct AttachmentsPanel: View {
    @ObservedObject var session: CodexSession
    @Environment(\.dismiss) private var dismiss
    @State private var files: [String] = []
    @State private var query = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let failure { Text(failure).foregroundStyle(.secondary) }
                else if files.isEmpty { Text("No text files available.").foregroundStyle(.secondary) }
                ForEach(files.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { path in
                    Toggle(path, isOn: Binding(get: { session.attachments.contains(path) }, set: {
                        if $0 { session.attachments.insert(path) } else { session.attachments.remove(path) }
                    }))
                }
            }.searchable(text: $query).navigationTitle("Attach Files")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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
                TextField("Git host", text: $gitHost).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let savedGitUsername { Text("Saved for \(savedGitUsername)").foregroundStyle(.secondary) }
                TextField("Username", text: $gitUser).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Personal access token", text: $gitToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(savedGitUsername == nil ? "Save Git Credentials" : "Replace Git Credentials") {
                    attempt("Git credentials saved.") {
                        let host = try GitCredential.Host(gitHost)
                        let username = gitUser.trimmingCharacters(in: .whitespacesAndNewlines)
                        let token = gitToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        try GitCredential(username: username, token: token).save(for: host)
                        savedGitUsername = username
                        gitToken = ""
                    }
                }.disabled(gitUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           gitToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let host, savedGitUsername != nil {
                    Button("Remove Git Credentials", role: .destructive) {
                        attempt("Git credentials removed.") {
                            try GitCredential.remove(for: host)
                            savedGitUsername = nil
                            gitUser = ""
                            gitToken = ""
                        }
                    }
                }
            } header: {
                Text("Git HTTPS")
            } footer: {
                Text("The app reuses these credentials for repositories on this host.")
            }
            if let notice { Text(notice).font(.footnote) }
        }
        .navigationTitle("Credentials")
        .alert("You’re using your ChatGPT plan", isPresented: $session.showPlanWelcome) {
            Button("Got It", role: .cancel) {}
        } message: {
            Text("Eligible Codex requests use your ChatGPT plan. Manage usage in your ChatGPT settings.")
        }
        .onAppear { loadGitCredentials(for: host) }
        .onChange(of: host?.address) { _ in
            loadGitCredentials(for: host)
            notice = nil
        }
    }

    private func loadGitCredentials(for host: GitCredential.Host?) {
        savedGitUsername = host.flatMap { GitCredential.shared(for: $0)?.username }
        gitUser = savedGitUsername ?? ""
        gitToken = ""
    }

    private func attempt(_ success: String, _ action: () throws -> Void) {
        do { try action(); notice = success }
        catch { notice = error.localizedDescription }
    }
}
