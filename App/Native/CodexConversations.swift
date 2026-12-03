import CryptoKit
import Foundation

struct CodexConversation: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String?
    var updatedAt = Date()
    var entries: [CodexEntry] = []
    var modelContext: Data?
    var cliThreadID: String?
    var attachments: Set<String> = []
    var notes = ""
    var usage = CodexUsage()

    var displayTitle: String {
        if let title { return title }
        let prompt = entries.first(where: { $0.kind == .you })?.text ?? ""
        let line = prompt.split(whereSeparator: \.isNewline).first ?? ""
        return line.isEmpty ? "New chat" : String(line.prefix(60)) + (line.count > 60 ? "…" : "")
    }
}

struct CodexConversationCatalog: Codable {
    var activeID: UUID?
    var conversations: [CodexConversation] = []
}

actor CodexConversationStore {
    private let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    static func scope(project: String, authentication: CodexAuthentication, identity: String) -> String {
        let identityKey = [project, authentication.rawValue, identity].joined(separator: "\u{0}")
        return SHA256.hash(data: Data(identityKey.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func load(_ scope: String) throws -> CodexConversationCatalog {
        do {
            let content = try Data(contentsOf: file(scope))
            return try JSONDecoder().decode(CodexConversationCatalog.self, from: content)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return CodexConversationCatalog()
        }
    }

    func save(_ catalog: CodexConversationCatalog, scope: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let content = try JSONEncoder().encode(catalog)
        try content.write(to: file(scope), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func file(_ scope: String) -> URL {
        directory.appendingPathComponent(scope).appendingPathExtension("json")
    }
}
