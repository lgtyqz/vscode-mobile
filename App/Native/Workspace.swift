import CryptoKit
import Foundation

struct WorkspaceError: LocalizedError {
    let message: String
    let code: String

    init(_ message: String, _ code: String = "unknown") {
        self.message = message
        self.code = code
    }

    var errorDescription: String? { message }
}

struct GitCredential: Codable {
    struct Host {
        let address: String

        init(_ text: String) throws {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = try? httpsURL("https://" + text),
                  url.path.isEmpty, url.query == nil, let host = Self(remote: url) else {
                throw WorkspaceError("Enter the Git host, such as github.com or git.example.com:8443.")
            }
            self = host
        }

        init?(remote: URL) {
            guard remote.scheme == "https", let name = remote.host, !name.isEmpty else { return nil }
            let port = remote.port ?? 443
            guard (1...65_535).contains(port) else { return nil }
            let lowercased = name.lowercased()
            let host = lowercased.contains(":") && !lowercased.hasPrefix("[") ? "[\(lowercased)]" : lowercased
            address = port == 443 ? host : "\(host):\(port)"
        }

        fileprivate var account: String { "git:https-host:\(address)" }
    }

    var username: String
    var token: String

    static func repositoryAccount(_ url: URL) -> String? {
        guard let host = Host(remote: url) else { return nil }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var path = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if host.address == "github.com" {
            path = path.lowercased()
            if path.hasSuffix(".git") { path.removeLast(4) }
        }
        guard !path.isEmpty else { return nil }
        return "git:https-repository:\(host.address)/\(path)"
    }

    static func repository(for url: URL, read: (String) -> String? = Secrets.read) -> GitCredential? {
        repositoryAccount(url).flatMap(read).flatMap(decode)
    }

    static func load(_ url: URL, read: (String) -> String? = Secrets.read) -> GitCredential? {
        guard let host = Host(remote: url) else { return nil }
        if let credential = repository(for: url, read: read) {
            return credential
        }
        if let shared = read(host.account) {
            return decode(shared)
        }
        return read("git:\(url.absoluteString)").flatMap(decode)
    }

    static func shared(for host: Host) -> GitCredential? {
        Secrets.read(host.account).flatMap(decode)
    }

    func save(for host: Host) throws {
        try save(account: host.account)
    }

    func save(account: String) throws {
        guard !username.isEmpty, !token.isEmpty, !username.utf8.contains(0), !token.utf8.contains(0) else {
            throw WorkspaceError("Enter a Git username and access token.")
        }
        let text = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        try Secrets.save(text, key: account)
    }

    static func remove(for host: Host) throws {
        // Keep a non-secret marker so removing a host key cannot re-enable a legacy repository key.
        try Secrets.save("null", key: host.account)
    }

    private static func decode(_ text: String) -> GitCredential? {
        try? JSONDecoder().decode(Self.self, from: Data(text.utf8))
    }
}

func httpsURL(_ text: String) throws -> URL {
    guard let parts = URLComponents(string: text), parts.scheme == "https", let host = parts.host,
          !host.isEmpty, parts.user == nil, parts.password == nil, parts.fragment == nil,
          let url = parts.url else { throw WorkspaceError("Enter an HTTPS URL without login credentials or a fragment.") }
    return url
}

struct CommandResult: Sendable {
    let output: String
    let status: Int32
}

struct WorkingTreeReview: Sendable {
    struct Change: Identifiable, Sendable {
        let status: String
        let original: String?
        let modified: String?
        let canCompare: Bool

        var path: String { modified ?? original ?? "" }
        var id: String { status + path }
    }

    let revision: String?
    let changes: [Change]
}

actor Workspace {
    private let fm = FileManager.default
    let projects: URL
    private(set) var selected: String?
    private var cwd = ""
    private let maxFileBytes = 16 * 1024 * 1024
    private var watched: [String: String] = [:]
    private var previous: [String: Stamp] = [:]

    struct Stamp: Equatable {
        let kind: Int
        let modified: Double
        let created: Double
        let size: Int

        var json: [String: Any] { ["type": kind, "mtime": modified, "ctime": created, "size": size] }
    }

    init(projects: URL) {
        self.projects = projects
    }

    func prepare() throws {
        try fm.createDirectory(at: projects, withIntermediateDirectories: true)
    }

    func names() throws -> [String] {
        try prepare()
        return try fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                          options: [.skipsHiddenFiles]).filter {
            let values = try $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values.isDirectory == true && values.isSymbolicLink != true
        }.map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func select(_ name: String) throws {
        guard try names().contains(name) else { throw WorkspaceError("Project is unavailable.", "missing") }
        selected = name
        cwd = ""
        watched.removeAll()
        previous.removeAll()
    }

    private func destination(_ name: String) throws -> URL {
        guard !name.isEmpty, !name.hasPrefix("."), name.count <= 100,
              !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: { $0.value < 32 }) else {
            throw WorkspaceError("Enter a project name without slashes or leading dots.")
        }
        try prepare()
        let url = projects.appendingPathComponent(name, isDirectory: true)
        guard !fm.fileExists(atPath: url.path), !isLink(url) else {
            throw WorkspaceError("A project with that name already exists.", "exists")
        }
        return url
    }

    func create(_ name: String) throws {
        try fm.createDirectory(at: destination(name), withIntermediateDirectories: false)
    }

    func importFolder(_ source: URL) throws -> String {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let name = source.lastPathComponent
        let target = try destination(name)
        let temp = projects.appendingPathComponent(".import-\(UUID())")
        defer { try? fm.removeItem(at: temp) }
        var coordinateError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinateError) { url in
            do {
                try self.fm.copyItem(at: url, to: temp)
                try self.validateImportedGit(temp)
            } catch { copyError = error }
        }
        if let error = coordinateError { throw error }
        if let error = copyError { throw error }
        try fm.moveItem(at: temp, to: target)
        return name
    }

    private func validateImportedGit(_ root: URL) throws {
        let git = root.appendingPathComponent(".git")
        guard fm.fileExists(atPath: git.path) || isLink(git) else { return }
        guard !isLink(git), (try? stamp(git).kind) == 2 else {
            throw WorkspaceError("Import a complete Git repository directory.")
        }
        if let objects = fm.enumerator(at: git, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            for case let entry as URL in objects where isLink(entry) {
                throw WorkspaceError("The imported Git metadata contains a symbolic link.")
            }
        }
        if fm.fileExists(atPath: git.appendingPathComponent("objects/info/alternates").path) ||
            fm.fileExists(atPath: git.appendingPathComponent("commondir").path) {
            throw WorkspaceError("The repository references Git metadata outside the imported directory.")
        }
    }

    func clone(_ text: String, name: String) throws {
        let remote = try httpsURL(text)
        let target = try destination(name)
        let temp = projects.appendingPathComponent(".clone-\(UUID())")
        defer { try? fm.removeItem(at: temp) }
        let result = callGit(root: temp, ["clone", remote.absoluteString], remote: remote)
        guard result.status == 0 else { throw WorkspaceError(result.output) }
        try fm.moveItem(at: temp, to: target)
    }

    private func root() throws -> URL {
        guard let name = selected else { throw WorkspaceError("Open a project first.", "missing") }
        let directory = projects.appendingPathComponent(name, isDirectory: true)
        guard !isLink(directory), try stamp(directory).kind == 2 else {
            throw WorkspaceError("The project directory is unavailable.", "missing")
        }
        return directory
    }

    func terminalDirectory(for name: String) throws -> URL {
        guard selected == name else { throw WorkspaceError("The active project changed.") }
        return try root()
    }

    func path(_ path: String) throws -> String {
        guard let name = selected, path == "/\(name)" || path.hasPrefix("/\(name)/") else {
            throw WorkspaceError("Path is outside the current project.", "denied")
        }
        return String(path.dropFirst(name.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func uri(_ relative: String) -> String {
        "/" + (selected ?? "") + (relative.isEmpty ? "" : "/" + relative)
    }

    private func relative(_ input: String, from directory: String = "") throws -> String {
        guard !input.utf8.contains(0) else { throw WorkspaceError("Invalid path.", "denied") }
        var parts = (input.hasPrefix("/") ? [] : directory.split(separator: "/").map(String.init))
        for part in input.split(separator: "/").map(String.init) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { throw WorkspaceError("Path is outside the project.", "denied") }
                parts.removeLast()
            } else {
                guard part.lowercased() != ".git" else { throw WorkspaceError("Use Git to access repository metadata.", "denied") }
                parts.append(part)
            }
        }
        return parts.joined(separator: "/")
    }

    private func resolved(_ relative: String) throws -> URL {
        let clean = try self.relative(relative)
        var url = try root()
        for part in clean.split(separator: "/") {
            url.appendPathComponent(String(part))
            guard !isLink(url) else { throw WorkspaceError("Symbolic links are unavailable.", "denied") }
        }
        return url
    }

    private func isLink(_ url: URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func stamp(_ url: URL) throws -> Stamp {
        guard fm.fileExists(atPath: url.path) else { throw WorkspaceError("File is missing.", "missing") }
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let type = attrs[.type] as? FileAttributeType
        let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let created = (attrs[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return Stamp(kind: type == .typeDirectory ? 2 : 1, modified: modified * 1000,
                     created: created * 1000, size: (attrs[.size] as? NSNumber)?.intValue ?? 0)
    }

    func stat(_ path: String) throws -> [String: Any] { try stamp(resolved(path)).json }

    func directory(_ path: String) throws -> [(String, Int)] {
        let url = try resolved(path)
        return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .filter { $0.lastPathComponent.lowercased() != ".git" && !isLink($0) }
            .map { ($0.lastPathComponent, try stamp($0).kind) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    func read(_ path: String, limit: Int? = nil) throws -> Data {
        let url = try resolved(path)
        let item = try stamp(url)
        guard item.kind != 2 else { throw WorkspaceError("This path is a directory.", "directory") }
        let limit = limit ?? maxFileBytes
        guard item.size <= limit else { throw WorkspaceError("File exceeds the \(limit) byte limit.") }
        let data = try Data(contentsOf: url)
        guard data.count <= limit else { throw WorkspaceError("File exceeds the \(limit) byte limit.") }
        return data
    }

    func version(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func write(_ path: String, bytes: Data, create: Bool, overwrite: Bool, expected: String?) throws {
        guard !path.isEmpty, bytes.count <= maxFileBytes else { throw WorkspaceError("Invalid file or size.", "denied") }
        let url = try resolved(path)
        let exists = fm.fileExists(atPath: url.path)
        guard exists || create else { throw WorkspaceError("File is missing.", "missing") }
        guard !exists || overwrite else { throw WorkspaceError("File already exists.", "exists") }
        if let expected {
            guard exists, version(try read(path)) == expected else {
                throw WorkspaceError("The file changed on disk. Reopen it before saving or applying edits.", "modified")
            }
        }
        try bytes.write(to: url, options: .atomic)
    }

    func mkdir(_ path: String) throws {
        try fm.createDirectory(at: resolved(path), withIntermediateDirectories: false)
    }

    func delete(_ path: String, recursive: Bool) throws {
        guard !path.isEmpty else { throw WorkspaceError("Cannot remove the project root.", "denied") }
        let url = try resolved(path)
        if try stamp(url).kind == 2, !recursive, try !fm.contentsOfDirectory(atPath: url.path).isEmpty {
            throw WorkspaceError("The directory is not empty.")
        }
        try fm.removeItem(at: url)
    }

    func move(_ path: String, to destination: String, overwrite: Bool) throws {
        guard !path.isEmpty, !destination.isEmpty else { throw WorkspaceError("Cannot move the project root.", "denied") }
        let from = try resolved(path), to = try resolved(destination)
        if path == destination { return }
        if fm.fileExists(atPath: to.path) {
            guard overwrite else { throw WorkspaceError("Destination already exists.", "exists") }
            _ = try fm.replaceItemAt(to, withItemAt: from)
        } else {
            try fm.moveItem(at: from, to: to)
        }
    }

    func watch(_ id: String, _ path: String) throws {
        let path = try self.path(path)
        if watched.count < 128 { watched[id] = path }
        let current = snapshot([path])
        previous.merge(current) { prior, _ in prior }
    }

    func unwatch(_ id: String) { watched.removeValue(forKey: id) }

    func changes() -> [[String: Any]] {
        guard selected != nil else { return [] }
        let paths = Set(watched.values).union([""])
        let current = snapshot(paths)
        let events = current.compactMap { item -> [String: Any]? in
            if previous[item.key] == nil { return ["path": uri(item.key), "type": 1] }
            if previous[item.key] != item.value { return ["path": uri(item.key), "type": 0] }
            return nil
        } + previous.keys.filter { current[$0] == nil }.map { ["path": uri($0), "type": 2] }
        previous = current
        return events
    }

    private func snapshot<S: Sequence>(_ paths: S) -> [String: Stamp] where S.Element == String {
        var items: [String: Stamp] = [:]
        for path in paths {
            guard let item = try? stamp(resolved(path)) else { continue }
            items[path] = item
            if item.kind == 2, let entries = try? directory(path) {
                for entry in entries.prefix(2000) {
                    let child = path.isEmpty ? entry.0 : path + "/" + entry.0
                    items[child] = try? stamp(resolved(child))
                }
            }
        }
        return items
    }

    func listFiles(subdir: String = "", limit: Int = 5000, includeHidden: Bool = false) throws -> [String] {
        let base = try resolved(subdir)
        guard let iter = fm.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            throw WorkspaceError("Cannot list this directory.")
        }
        var paths: [String] = []
        let skip = [".git", "node_modules", ".build", "DerivedData"]
        let directory = try relative(subdir)
        for case let file as URL in iter {
            let name = file.lastPathComponent
            let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if skip.contains(name) || values.isSymbolicLink == true || (!includeHidden && name.hasPrefix(".")) {
                iter.skipDescendants()
                continue
            }
            if values.isDirectory != true {
                // Foundation may enumerate a canonical container URL with a different prefix.
                let suffix = file.pathComponents.suffix(iter.level).joined(separator: "/")
                paths.append(directory.isEmpty ? suffix : directory + "/" + suffix)
                if paths.count >= limit { break }
            }
        }
        return paths.sorted()
    }

    func search(_ query: String, regex: Bool, caseSensitive: Bool, wordMatch: Bool, limit: Int,
                restrict: Set<String>? = nil, nativePaths: Bool = false) throws -> [[String: Any]] {
        guard !query.isEmpty, query.count <= 512, limit > 0 else { return [] }
        let literal = regex ? query : NSRegularExpression.escapedPattern(for: query)
        let pattern = wordMatch ? "\\b(?:\(literal))\\b" : literal
        let matcher = try NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : .caseInsensitive)
        let files = try restrict.map { $0.sorted() } ?? listFiles(includeHidden: true)
        var matches: [[String: Any]] = []
        for file in files {
            guard let data = try? read(file, limit: 256 * 1024), !data.contains(0),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for (line, chunk) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let row = String(chunk.prefix(4096))
                for match in matcher.matches(in: row, range: NSRange(row.startIndex..., in: row)) {
                    matches.append(["path": nativePaths ? uri(file) : file, "line": line, "column": match.range.location,
                                    "length": match.range.length, "text": row])
                    if matches.count >= limit { return matches }
                }
            }
        }
        return matches
    }

    func findFiles(_ query: String, limit: Int) throws -> [String] {
        try listFiles(includeHidden: true).filter { path in
            query.isEmpty || path.localizedCaseInsensitiveContains(query)
        }.prefix(max(0, limit)).map(uri)
    }

    func terminal(_ line: String, changeDirectory: Bool = true) throws -> CommandResult {
        let args = try Self.split(line)
        guard let cmd = args.first else { return CommandResult(output: "", status: 0) }
        let operands = Array(args.dropFirst())
        let base = changeDirectory ? cwd : ""
        var output = ""
        switch (cmd, operands.count) {
        case ("help", 0):
            output = """
            pwd  cd [dir]  ls [dir]  cat file  mkdir dir  touch file  cp from to  mv from to  rm file  clear
            git init | status | diff [--staged] [path] | add path | add -A | commit -m "message" | log
            git config user.name "Name" | git config user.email "you@example.com"
            git branch [name] | switch name | remote add origin https://… | remote set-url --push origin https://… | fetch | pull | push
            """
        case ("pwd", 0):
            output = "/" + base
        case ("cd", 0...1):
            guard changeDirectory else { throw WorkspaceError("Codex commands start at the workspace root.") }
            let path = operands.isEmpty ? "" : try relative(operands[0], from: base)
            guard try stamp(resolved(path)).kind == 2 else { throw WorkspaceError("This path is not a directory.") }
            cwd = path
        case ("ls", 0...1):
            let path = try relative(operands.first ?? ".", from: base)
            output = try directory(path).map { $0.0 + ($0.1 == 2 ? "/" : "") }.joined(separator: "\n")
        case ("cat", 1):
            let data = try read(relative(operands[0], from: base), limit: 256 * 1024)
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                throw WorkspaceError("cat expects a UTF-8 text file.")
            }
            output = text
        case ("mkdir", 1):
            try mkdir(relative(operands[0], from: base))
        case ("touch", 1):
            let path = try relative(operands[0], from: base)
            let url = try resolved(path)
            if fm.fileExists(atPath: url.path) {
                try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            } else {
                try write(path, bytes: Data(), create: true, overwrite: false, expected: nil)
            }
        case ("cp", 2):
            let from = try resolved(relative(operands[0], from: base))
            guard try stamp(from).kind == 1 else { throw WorkspaceError("cp expects a file.") }
            try fm.copyItem(at: from, to: resolved(relative(operands[1], from: base)))
        case ("mv", 2):
            try move(relative(operands[0], from: base), to: relative(operands[1], from: base), overwrite: false)
        case ("rm", 1):
            let path = try relative(operands[0], from: base)
            guard try stamp(resolved(path)).kind == 1 else { throw WorkspaceError("rm expects a file.") }
            try delete(path, recursive: false)
        case ("git", 1...64):
            return try git(operands, from: base)
        default:
            throw WorkspaceError("Unsupported command or arguments. Type help.")
        }
        return CommandResult(output: output, status: 0)
    }

    func workingTreeReview() throws -> WorkingTreeReview {
        let result = try git(["review"])
        guard result.status == 0 else { throw WorkspaceError(result.output) }
        let lines = result.output.split(separator: "\n")
        guard let revision = lines.first else { throw WorkspaceError("Could not read the current Git revision.") }

        func path(_ hex: Substring) -> String? {
            guard !hex.isEmpty else { return nil }
            let bytes = Array(hex.utf8)
            guard bytes.count.isMultiple(of: 2) else { return nil }
            var decoded = Data()
            for index in stride(from: 0, to: bytes.count, by: 2) {
                guard let byte = UInt8(String(decoding: bytes[index...index + 1], as: UTF8.self), radix: 16) else { return nil }
                decoded.append(byte)
            }
            guard let name = String(data: decoded, encoding: .utf8), (try? relative(name)) == name else { return nil }
            return name
        }

        let changes = lines.dropFirst().compactMap { line -> WorkingTreeReview.Change? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 4 else { return nil }
            let original = path(fields[2])
            let modified = path(fields[3])
            guard fields[2].isEmpty == (original == nil), fields[3].isEmpty == (modified == nil),
                  original != nil || modified != nil else { return nil }
            return WorkingTreeReview.Change(status: String(fields[0]), original: original, modified: modified, canCompare: fields[1] == "1")
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return WorkingTreeReview(revision: revision == "-" ? nil : String(revision), changes: changes)
    }

    func committedFile(_ path: String, revision: String, metadataOnly: Bool = false) throws -> (size: Int, data: Data) {
        guard revision.utf8.count == 40, revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              try relative(path) == path else { throw WorkspaceError("Invalid Git revision or path.", "denied") }
        let root = try gitRoot()
        var size = 0
        var bytes: UnsafeMutablePointer<CChar>?
        let result = withUnsafeMutablePointer(to: &bytes) {
            workspace_git_blob(root.path, revision, path, maxFileBytes, &size, metadataOnly ? nil : $0)
        }
        defer { workspace_git_free(bytes) }
        guard result == 0 else { throw WorkspaceError("Could not read \(path) from the commit.", "missing") }
        return (size, bytes.map { Data(bytes: $0, count: size) } ?? Data())
    }

    private func gitRoot() throws -> URL {
        let root = try root()
        let metadata = root.appendingPathComponent(".git")
        if isLink(metadata) || (fm.fileExists(atPath: metadata.path) && (try? stamp(metadata).kind) != 2) {
            throw WorkspaceError("This Git metadata is outside the project.", "denied")
        }
        return root
    }

    func git(_ args: [String], from base: String = "") throws -> CommandResult {
        let root = try gitRoot()
        var args = args
        guard let cmd = args.first, cmd != "clone", !args.contains(where: { $0.utf8.contains(0) }) else {
            throw WorkspaceError("Clone repositories from Projects.")
        }
        if cmd == "remote", (args.count == 4 && ["add", "set-url"].contains(args[1])) ||
            (args.count == 5 && Array(args[1...3]) == ["set-url", "--push", "origin"]) {
            let last = args.count - 1
            args[last] = try httpsURL(args[last]).absoluteString
        }
        if cmd == "add" || cmd == "diff" {
            var isPath = false
            for index in args.indices.dropFirst() {
                if args[index] == "--", !isPath { isPath = true; continue }
                if !isPath && args[index].hasPrefix("-") { continue }
                let clean = try relative(args[index], from: base)
                _ = try resolved(clean)
                args[index] = clean.isEmpty ? "." : clean
            }
        }
        if ["fetch", "pull", "push"].contains(cmd) {
            let lookup = callGit(root: root, cmd == "push" ? ["remote", "get-url", "--push", "origin"] : ["remote", "-v"])
            guard lookup.status == 0 else { return lookup }
            return callGit(root: root, args, remote: try httpsURL(lookup.output))
        }
        return callGit(root: root, args)
    }

    private func callGit(root: URL, _ args: [String], remote: URL? = nil) -> CommandResult {
        let storage = args.map { strdup($0) }
        defer { storage.forEach { free($0) } }
        let argv = storage.map { $0.map { UnsafePointer<CChar>($0) } }
        var output: UnsafeMutablePointer<CChar>?
        let credential = remote.flatMap { GitCredential.load($0) }
        let isPush = args.first == "push"
        let basicToken = isPush ? credential.map {
            Data("\($0.username):\($0.token)".utf8).base64EncodedString()
        } : nil
        let pushAuthorization = basicToken.map { "Authorization: Basic " + $0 }
        let rc = workspace_git(root.path, Int32(argv.count), argv, remote?.absoluteString, credential?.username,
                              credential?.token, pushAuthorization, &output)
        defer { workspace_git_free(output) }
        var message = output.map { String(cString: $0) } ?? ""
        if isPush, rc != 0, let remote, let host = GitCredential.Host(remote: remote) {
            let secrets = [basicToken, credential?.token, URLComponents(url: remote, resolvingAgainstBaseURL: false)?.percentEncodedQuery]
            for secret in secrets.compactMap({ $0 }) where !secret.isEmpty {
                message = message.replacingOccurrences(of: secret, with: "[redacted]")
            }
            message += "Push destination: \(host.address)\(remote.path)\n"
            if host.address == "github.com", credential?.token.hasPrefix("github_pat_") == true,
               message.contains("403") {
                message += "Check the fine-grained token’s resource owner, repository access, Contents (read and write), and organization approval.\n"
            }
            if pushAuthorization != nil {
                message += "Authentication: saved HTTPS credentials configured for the push request.\n"
            } else {
                message += "Authentication: no saved HTTPS credentials found for this push URL.\n"
            }
        }
        return CommandResult(output: message, status: rc)
    }

    static func split(_ line: String) throws -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        var started = false
        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\", quote != "'" {
                escaped = true
                started = true
            } else if let q = quote {
                if q == ch { quote = nil } else { current.append(ch) }
            } else if ch == "'" || ch == "\"" {
                quote = ch
                started = true
            } else if ch.isWhitespace {
                if started { words.append(current) }
                current = ""
                started = false
            } else {
                current.append(ch)
                started = true
            }
        }
        guard quote == nil, !escaped else { throw WorkspaceError("Close the quote or complete the escape.") }
        if started { words.append(current) }
        return words
    }
}
