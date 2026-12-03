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
                Button { model.command("workbench.action.navigateBack") } label: {
                    Image(systemName: "arrow.backward").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Go Back")
                }
                .keyboardShortcut("-", modifiers: .control)
                .disabled(!model.ready)
                Button { model.command("workbench.action.showCommands") } label: {
                    Image(systemName: "command").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Command Palette")
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!model.ready)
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
                item("Git", shortcut: "g", icon: { GitBranchIcon() }) { model.panel = .git }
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
        item(text, shortcut: shortcut, requiresProject: requiresProject, icon: {
            Image(systemName: icon).font(.system(size: 17))
        }, action: action)
    }

    private func item<Icon: View>(_ text: String, shortcut: KeyEquivalent, requiresProject: Bool = true,
                                 @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                icon().accessibilityHidden(true)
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

private struct GitBranchIcon: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 4.5, y: 5.1))
            path.addLine(to: CGPoint(x: 4.5, y: 12.9))
            path.move(to: CGPoint(x: 4.5, y: 11.9))
            path.addCurve(to: CGPoint(x: 13.5, y: 5.1),
                          control1: CGPoint(x: 4.5, y: 6.5), control2: CGPoint(x: 13.5, y: 10.6))
            for node in [CGPoint(x: 4.5, y: 3.25), CGPoint(x: 4.5, y: 14.75), CGPoint(x: 13.5, y: 3.25)] {
                path.addEllipse(in: CGRect(x: node.x - 1.85, y: node.y - 1.85, width: 3.7, height: 3.7))
            }
        }
        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .frame(width: 18, height: 18)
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
                    Section("Working Tree") {
                        let changes = model.gitReview?.changes ?? []
                        if changes.contains(where: \.canCompare) {
                            Button { Task { await model.showDiff() } } label: {
                                Label("View All Changes", systemImage: "doc.on.doc")
                            }.disabled(!model.ready)
                        } else if changes.isEmpty {
                            Text("No changes compared with HEAD.").foregroundStyle(.secondary)
                        }
                        ForEach(changes) { change in
                            HStack {
                                Text(change.status).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                Button { Task { await model.showDiff(change) } } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(change.path).lineLimit(2)
                                        if let original = change.original, original != change.path {
                                            Text(original).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        } else if !change.canCompare {
                                            Text("No file contents to compare").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }.disabled(!change.canCompare || !model.ready)
                                Spacer()
                                Button {
                                    let paths = [change.original, change.modified].compactMap { $0 }
                                    Task { await model.git(["add", "--"] + (paths.first == paths.last ? [change.path] : paths)) }
                                } label: {
                                    Image(systemName: "plus").accessibilityLabel("Stage \(change.path)")
                                }
                            }.buttonStyle(.borderless)
                        }
                        if !model.gitStatus.isEmpty {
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

private struct CodexSelectableText: UIViewRepresentable {
    let text: String
    var monospaced = false
    var selectionChanged: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = monospaced ? .monospacedSystemFont(ofSize: 14, weight: .regular) : .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = !monospaced
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.selectionChanged = selectionChanged
        guard view.text != text else { return }
        let oldSelection = view.selectedRange
        view.text = text
        if oldSelection.length > 0 && NSMaxRange(oldSelection) <= text.utf16.count {
            view.selectedRange = oldSelection
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: ceil(uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var selectionChanged: ((Bool) -> Void)?

        func textViewDidChangeSelection(_ textView: UITextView) {
            DispatchQueue.main.async { [weak self, weak textView] in
                self?.selectionChanged?((textView?.selectedRange.length ?? 0) > 0)
            }
        }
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
    @State private var showQuotaAccount = false
    @State private var selectedEntry: UUID?
    @State private var readingText: ReadingText?

    private struct ReadingText: Identifiable {
        let id = UUID()
        let title: String
        let text: String
        var monospaced = false
    }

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
                    if session.usesAppServer {
                        Picker("Model", selection: Binding(get: { session.cliModel }, set: session.changeCLIModel)) {
                            Text(session.loadingModels ? "Loading models…" : "Default model").tag("")
                            ForEach(session.cliCatalog.models) { option in Text(option.title).tag(option.id) }
                        }.labelsHidden().disabled(session.busy || session.loadingModels)
                    } else if session.authentication == .chatGPT {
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
                        if session.usesAppServer {
                            Toggle("Plan Mode", isOn: $session.cliPlan)
                            if let tiers = session.cliSelectedModel?.tiers, !tiers.isEmpty {
                                Picker("Service Tier", selection: $session.cliServiceTier) {
                                    Text("Default").tag("")
                                    ForEach(tiers) { tier in Text(tier.title).tag(tier.id) }
                                }
                            }
                            if session.workspaceAccess && !session.cliCatalog.skills.isEmpty {
                                Picker("Skill for Next Prompt", selection: Binding(get: { session.cliSkill?.id ?? "" }, set: { id in
                                    session.cliSkill = session.cliCatalog.skills.first { $0.id == id }
                                })) {
                                    Text("None").tag("")
                                    ForEach(session.cliCatalog.skills) { skill in Text(skill.name).tag(skill.id) }
                                }
                            }
                            Button("Refresh Models and Skills") { Task { await session.loadCLICatalog() } }
                        }
                        ForEach(session.servers) { server in
                            Toggle(server.label, isOn: Binding(get: { server.enabled }, set: { session.setServer(server.id, enabled: $0) }))
                        }
                        Button("Settings") { showSettings = true }
                    } label: { Label("Tools", systemImage: "slider.horizontal.3") }
                        .disabled(session.busy)
                }.padding(.horizontal, 12).frame(minHeight: 44)
                Picker("Reasoning effort", selection: $session.effort) {
                    ForEach(session.usesAppServer ? session.cliEfforts : ReasoningEffort.allCases, id: \.self) { effort in
                        Text(effort.title).tag(effort)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(session.busy)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                if session.authentication == .chatGPT && session.canUseChatGPTPlan {
                    Text(session.chatGPTUsageStatus?.title ?? "Using ChatGPT plan")
                        .foregroundStyle(session.chatGPTUsageStatus == nil ? Color.primary : Color.orange)
                        .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.bottom, 6)
                }
                if let accessError = session.modelAccessError {
                    Text(accessError).font(.caption).foregroundStyle(.orange)
                        .padding(.horizontal, 12).padding(.bottom, 6)
                }
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if let error = session.conversationError {
                                Text(error).foregroundStyle(.orange)
                            }
                            if session.loadingConversations {
                                ProgressView("Loading sessions")
                            } else if !session.canSend && !session.authenticating && !session.loadingModels {
                                if session.usesAppServer && session.authentication == .chatGPT && !session.hasCodexQuotaAccount {
                                    Button("Connect Codex") { showQuotaAccount = true }.buttonStyle(.borderedProminent)
                                } else if !session.usesAppServer && session.authentication == .chatGPT && session.canUseChatGPTPlan {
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
                                    CodexSelectableText(text: entry.text) { selected in
                                        if selected { selectedEntry = entry.id }
                                        else if selectedEntry == entry.id { selectedEntry = nil }
                                    }.onDisappear {
                                        if selectedEntry == entry.id { selectedEntry = nil }
                                    }
                                    if let detail = entry.toolDetail {
                                        Button("Tool Details") {
                                            readingText = ReadingText(title: "Tool Details", text: detail, monospaced: true)
                                        }.font(.caption)
                                    }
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
                    .onChange(of: session.entries.last?.text) { _ in
                        if selectedEntry == nil { scroll.scrollTo("codex-end", anchor: .bottom) }
                    }
                    .onChange(of: session.conversationID) { _ in scroll.scrollTo("codex-end", anchor: .bottom) }
                }
                if let request = session.approval, request.kind == .standard { approval(request) }
                Divider()
                usagePanel
                Divider()
                HStack(alignment: .bottom) {
                    TextField(session.cliSteering ? "Steer Codex" : "Ask Codex", text: $prompt, axis: .vertical)
                        .lineLimit(1...4).accessibilityIdentifier("codex-prompt")
                        .focused($promptFocused)
                    if session.busy && session.cliSteering && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            session.steerCLI(prompt)
                            prompt = ""
                        } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.title2).accessibilityLabel("Steer")
                        }.disabled(session.approval != nil || !session.cliQuestions.isEmpty)
                    }
                    Button {
                        if session.busy { session.interruptCLI() }
                        else { session.send(prompt); prompt = "" }
                    } label: {
                        Image(systemName: session.busy ? "stop.circle.fill" : "arrow.up.circle.fill")
                            .font(.title2).accessibilityLabel(session.busy ? "Stop" : "Send")
                    }.disabled(!session.busy && (!session.canSend || session.codexQuotaAction == .connect ||
                        session.codexQuotaAction == .disconnect || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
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
                    ToolbarItem(placement: .secondaryAction) {
                        Button("Select Transcript") { openTranscript() }.disabled(session.entries.isEmpty)
                    }
                    if session.usesAppServer {
                        ToolbarItem(placement: .secondaryAction) {
                            Button("Compact Context") { session.compactCLI() }.disabled(!session.canCompactCLI)
                        }
                        ToolbarItem(placement: .secondaryAction) {
                            Button("Review Working Tree") {
                                session.reviewCLIWorkingTree()
                            }.disabled(session.busy || !session.canSend || !session.workspaceAccess)
                        }
                        if let diff = session.cliDiff, !diff.isEmpty {
                            ToolbarItem(placement: .secondaryAction) {
                                Button("Turn Diff") { readingText = ReadingText(title: "Turn Diff", text: diff, monospaced: true) }
                            }
                        }
                    }
                }
        }.onChange(of: session.conversationID) { _ in
            prompt = ""
            promptFocused = false
            selectedEntry = nil
        }.onChange(of: session.approval?.id) { _ in
            if session.approval?.kind == .terminal { promptFocused = false }
        }.sheet(item: terminalApproval) { request in
            terminalApprovalSheet(request)
        }.sheet(isPresented: Binding(get: { !session.cliQuestions.isEmpty }, set: { if !$0 { session.answerCLIQuestions([:]) } })) {
            CodexCLIQuestionsPanel(questions: session.cliQuestions, submit: session.answerCLIQuestions)
        }.sheet(isPresented: $showSessions) { CodexSessionsPanel(session: session) }
            .sheet(isPresented: $showContext) { CodexContextPanel(session: session) }
            .sheet(isPresented: $showSettings) { SettingsPanel(model: model, session: session, nested: true) }
            .sheet(isPresented: $showQuotaAccount) { CodexQuotaAccountPanel(model: model, session: session) }
            .sheet(item: $readingText) { contents in
                NavigationStack {
                    ScrollView {
                        CodexSelectableText(text: contents.text, monospaced: contents.monospaced).padding()
                    }.navigationTitle(contents.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { readingText = nil } } }
                }
            }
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
                if !session.usesAppServer, session.authentication == .chatGPT, session.chatGPTModels.isEmpty {
                    await session.loadChatGPTModels()
                }
            }
            .task(id: session.cliCatalogIdentity) {
                await session.restoreCodexSignIn()
                if !Task.isCancelled { await session.loadCLICatalog() }
            }
            .task(id: session.authentication) {
                guard session.authentication == .chatGPT else { return }
                while !Task.isCancelled {
                    session.refreshCodexQuota()
                    do { try await Task.sleep(for: .seconds(60)) }
                    catch { return }
                }
            }
    }

    private func openTranscript() {
        let text = session.entries.map { entry in
            if let detail = entry.toolDetail {
                let name = entry.text.split(separator: "\n", maxSplits: 1).first ?? ""
                return "\(entry.kind.rawValue) · \(name)\n\(detail)"
            }
            return "\(entry.kind.rawValue)\n\(entry.text)"
        }.joined(separator: "\n\n")
        readingText = ReadingText(title: "Transcript", text: text)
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
                CodexSelectableText(text: request.detail, monospaced: true)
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
            ScrollView {
                CodexSelectableText(text: request.detail, monospaced: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 150)
            approvalButtons(for: request)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground))
    }

    private var usagePanel: some View {
        TimelineView(.periodic(from: .now, by: 15)) { tick in
            let limits = session.apiRateLimits[session.model]
            let windows = limits?.currentWindows(at: tick.date) ?? []
            let mostConstrained = windows.compactMap { window in
                window.remainingFraction.map { (kind: window.kind, fraction: $0) }
            }.min { $0.fraction < $1.fraction }
            let nextReset = windows.compactMap { window in
                window.resetsAt.map { (kind: window.kind, date: $0) }
            }.min { $0.date < $1.date }
            let accountWindows = session.canUseChatGPTPlan ? session.codexQuota?.currentWindows(at: tick.date) ?? [] : []
            let accountSummary = accountWindows.min { $0.remainingFraction < $1.remainingFraction }
            let accountReset = accountWindows.compactMap(\.resetsAt).min()
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    if session.authentication == .apiKey {
                        if session.usesAppServer {
                            Text("App Server reports token counts. Project limits and spending are available on OpenAI Platform.")
                                .foregroundStyle(.secondary)
                        } else if windows.isEmpty {
                            Text(limits == nil ? "Rate limits appear when OpenAI reports them." : "Send a prompt for refreshed rate limits.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(windows) { window in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(window.kind.title)
                                        Spacer()
                                        if let fraction = window.remainingFraction {
                                            Text("\(usagePercentage(fraction)) left")
                                        } else {
                                            Text("\(window.remaining) left · Percentage unavailable")
                                        }
                                    }
                                    if let reset = window.resetsAt {
                                        Text("Resets at \(resetTime(reset, relativeTo: tick.date))")
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("Reset time unavailable").foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if let limits {
                                Text("Reported \(limits.reportedAt.formatted(date: .omitted, time: .shortened))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Link("API usage and spending", destination: CodexRateLimits.usageURL)
                    } else {
                        ForEach(accountWindows) { window in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(window.title)
                                    Spacer()
                                    Text("\(usagePercentage(window.remainingFraction)) left")
                                }
                                if let reset = window.resetsAt {
                                    Text("Resets at \(resetTime(reset, relativeTo: tick.date))").foregroundStyle(.secondary)
                                }
                            }
                        }
                        if let error = session.codexQuotaError { Text(error).foregroundStyle(.orange) }
                        else if session.codexQuotaAction == .refresh { ProgressView("Refreshing Codex usage") }
                        else if session.hasCodexQuotaAccount && accountWindows.isEmpty {
                            Text("Waiting for current Codex limits.").foregroundStyle(.secondary)
                        }
                        Button(session.hasCodexQuotaAccount ? "Manage Codex Account" : "Connect Codex Account") {
                            showQuotaAccount = true
                        }
                    }
                }.font(.caption)
                usage("This turn", session.usage)
                if let contextWindow = session.cliContextWindow {
                    Text("Context window \(contextWindow.formatted()) tokens").font(.caption2).foregroundStyle(.secondary)
                }
                usage("All requests in this app", session.total)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Usage").font(.subheadline.weight(.medium))
                        Spacer()
                        if session.authentication == .apiKey, let mostConstrained {
                            Text("\(mostConstrained.kind.title) · \(usagePercentage(mostConstrained.fraction)) left")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if session.authentication == .chatGPT, let accountSummary {
                            Text("\(accountSummary.title) · \(usagePercentage(accountSummary.remainingFraction)) left")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if session.authentication == .apiKey, let nextReset {
                        Text("Next reset at \(resetTime(nextReset.date, relativeTo: tick.date)) · \(nextReset.kind.title)")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if session.authentication == .chatGPT, let accountReset {
                        Text("Next Codex reset at \(resetTime(accountReset, relativeTo: tick.date))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.accessibilityIdentifier("codex-usage")
            }
        }.padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func usagePercentage(_ fraction: Double) -> String {
        let format = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(0...1))
        if fraction > 0 && fraction < 0.001 { return "<\(0.001.formatted(format))" }
        if fraction > 0.999 && fraction < 1 { return ">\(0.999.formatted(format))" }
        return fraction.formatted(format)
    }

    private func resetTime(_ date: Date, relativeTo now: Date) -> String {
        date.formatted(date: Calendar.current.isDate(date, inSameDayAs: now) ? .omitted : .abbreviated, time: .standard)
    }

    private func usage(_ title: String, _ counts: CodexUsage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
            Text("Input \(counts.input) · Cached \(counts.cached) · Output \(counts.output) · Reasoning \(counts.reasoning)")
            if session.authentication == .apiKey && !session.usesAppServer {
                Text("Web searches \(counts.searches) · Est. $\(counts.estimatedUSD, specifier: "%.4f")\(counts.partial ? " · Partial" : "")")
            } else {
                Text("Web searches \(counts.searches)\(counts.partial ? " · Partial" : "")")
            }
        }.font(.caption2).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
}

private struct CodexCLIQuestionsPanel: View {
    let questions: [CodexCLIQuestion]
    let submit: ([String: String]) -> Void
    @State private var answers: [String: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                ForEach(questions) { question in
                    Section(question.title) {
                        Text(question.text)
                        ForEach(question.options) { option in
                            Button {
                                answers[question.id] = option.label
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    if answers[question.id] == option.label {
                                        Label(option.label, systemImage: "checkmark.circle.fill")
                                    } else { Text(option.label) }
                                    if !option.description.isEmpty { Text(option.description).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        if question.options.isEmpty || question.allowsOther {
                            let value = Binding(get: { answers[question.id] ?? "" }, set: { answers[question.id] = $0 })
                            if question.secret { SecureField("Answer", text: value) }
                            else { TextField("Answer", text: value) }
                        }
                    }
                }
            }.navigationTitle("Codex Questions").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Skip") { submit([:]) } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") { submit(answers) }.disabled(answers.values.allSatisfy(\.isEmpty))
                    }
                }
        }
    }
}

private struct CodexQuotaAccountPanel: View {
    let model: AppModel
    @ObservedObject var session: CodexSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let code = session.codexQuotaDeviceCode {
                    Section("Device Sign-In") {
                        CodexSelectableText(text: code.userCode, monospaced: true)
                        Button("Copy Code and Open Sign-In") {
                            UIPasteboard.general.string = code.userCode
                            model.openCodexDeviceSignIn(code)
                        }
                        Text("After signing in, paste the code on OpenAI’s device page and approve the device.")
                            .font(.caption).foregroundStyle(.secondary)
                        ProgressView("Waiting for authorization…")
                    }
                } else if session.codexQuotaAction != nil {
                    ProgressView(session.codexQuotaAction == .connect ? "Starting Codex sign-in…" : "Updating Codex account…")
                } else if session.hasCodexQuotaAccount {
                    Section("Codex Account") {
                        if let email = session.cliAccountEmail ?? session.codexQuota?.email { Text(email) }
                        Button("Refresh Usage") { session.refreshCodexQuota() }.disabled(!session.canUseChatGPTPlan || session.busy)
                        Button("Sign Out of Codex", role: .destructive) { session.runCodexQuota(.disconnect) }.disabled(session.busy)
                    }
                } else {
                    Section {
                        Button("Connect Codex") { session.runCodexQuota(.connect) }
                            .disabled(session.busy || (session.authentication != .chatGPT) || (!session.usesAppServer && !session.canUseChatGPTPlan))
                    } footer: {
                        Text("Sign in with ChatGPT to use your plan and see your Codex limits.")
                    }
                }
                if let error = session.codexQuotaError { Text(error).foregroundStyle(.orange) }
            }.navigationTitle("Codex Account").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(session.codexQuotaAction == .connect ? "Cancel" : "Done") {
                            if session.codexQuotaAction == .connect { session.stopCodexQuotaAction() }
                            dismiss()
                        }
                    }
                }
                .interactiveDismissDisabled(session.codexQuotaAction == .connect)
                .onChange(of: session.codexQuotaDeviceCode?.id) { code in
                    if code == nil { model.closeCodexDeviceSignIn() }
                }
        }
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
                        if conversation.cliThreadID != nil {
                            Button("Fork") { session.forkCLIConversation(conversation); dismiss() }.tint(.blue)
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
    @State private var showCodexAccount = false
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
                if session.usesAppServer {
                    if let email = session.cliAccountEmail { Label(email, systemImage: "person.crop.circle") }
                    Button(session.hasCodexQuotaAccount ? "Manage Codex Account" : "Continue with ChatGPT") {
                        if session.authentication != .chatGPT { session.useAuthentication(.chatGPT) }
                        showCodexAccount = true
                    }.disabled(session.busy || session.loadingModels)
                } else {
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
                }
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
        .sheet(isPresented: $showCodexAccount) { CodexQuotaAccountPanel(model: model, session: session) }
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
