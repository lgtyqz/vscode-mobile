import Foundation
import XCTest
@testable import MobileWorkspace

final class WorkspaceTests: XCTestCase {
    func testWorkingTreeReviewUsesCommittedBaseAndSavedContents() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Review")
        try await workspace.select("Review")
        for args in [["init"], ["config", "user.name", "Example"], ["config", "user.email", "dev@example.test"]] {
            let result = try await workspace.git(args)
            XCTAssertEqual(result.status, 0, result.output)
        }
        func write(_ path: String, _ text: String) async throws {
            try await workspace.write(path, bytes: Data(text.utf8), create: true, overwrite: true, expected: nil)
        }
        try await write("example.ts", "const value = 'base';\n")
        try await write("deleted.ts", "let removed = true;\n")
        try await write("renamed from.ts", "export function example() { return 42; }\n")
        try await write(".gitignore", "ignored.tmp\n")
        let unborn = try await workspace.workingTreeReview()
        XCTAssertNil(unborn.revision)
        XCTAssertTrue(unborn.changes.allSatisfy { $0.status == "A" && $0.original == nil })
        for args in [["add", "-A"], ["commit", "-m", "Base"]] {
            let result = try await workspace.git(args)
            XCTAssertEqual(result.status, 0, result.output)
        }
        try await write("example.ts", "const value = 'staged';\n")
        _ = try await workspace.git(["add", "--", "example.ts"])
        try await write("example.ts", "const value = 'working';\n")
        try await workspace.delete("deleted.ts", recursive: false)
        try await workspace.move("renamed from.ts", to: "renamed to.ts", overwrite: false)
        try await write("new with spaces.ts", "export const newFile = true;\n")
        try await write("ignored.tmp", "ignored\n")

        let review = try await workspace.workingTreeReview()
        let changes = Dictionary(uniqueKeysWithValues: review.changes.map { ($0.path, $0) })
        XCTAssertEqual(changes.mapValues(\.status), ["example.ts": "M", "deleted.ts": "D", "renamed to.ts": "R", "new with spaces.ts": "A"])
        XCTAssertEqual(changes["renamed to.ts"]?.original, "renamed from.ts")
        let revision = try XCTUnwrap(review.revision)
        let base = try await workspace.committedFile("example.ts", revision: revision)
        XCTAssertEqual(String(decoding: base.data, as: UTF8.self), "const value = 'base';\n")
        try await write("example.ts", "const value = 'base';\n")
        let reverted = try await workspace.workingTreeReview()
        XCTAssertFalse(reverted.changes.contains { $0.path == "example.ts" })
    }

    func testLocalGitAndRestart() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let workspace = Workspace(projects: temp)
        try await workspace.create("Sample")
        try await workspace.select("Sample")
        for command in ["git init", "git config user.name Example", "git config user.email dev@example.test",
                        "touch 'a file.swift'", "git add 'a file.swift'", "git commit -m 'First commit'"] {
            let result = try await workspace.terminal(command)
            XCTAssertEqual(result.status, 0, "\(command): \(result.output)")
        }
        try await workspace.write("a file.swift", bytes: Data("let value = 1\n".utf8), create: false, overwrite: true, expected: nil)
        let diff = try await workspace.terminal("git diff -- 'a file.swift'")
        XCTAssertEqual(diff.status, 0)
        XCTAssertTrue(diff.output.contains("+let value = 1"))
        let dirty = try await workspace.terminal("git branch other")
        XCTAssertEqual(dirty.status, 0)
        let refused = try await workspace.terminal("git switch other")
        XCTAssertNotEqual(refused.status, 0)
        XCTAssertTrue(refused.output.contains("local changes"))

        let restarted = Workspace(projects: temp)
        try await restarted.select("Sample")
        let log = try await restarted.terminal("git log --oneline")
        XCTAssertTrue(log.output.contains("First commit"))
        let data = try await restarted.read("a file.swift")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "let value = 1\n")
    }

    func testPathBoundariesAndStaleSave() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let workspace = Workspace(projects: temp)
        try await workspace.create("A")
        try await workspace.select("A")
        let original = Data("original".utf8)
        try await workspace.write("a.txt", bytes: original, create: true, overwrite: false, expected: nil)
        let version = await workspace.version(original)
        let file = temp.appendingPathComponent("A/a.txt")
        try Data("external".utf8).write(to: file)
        do {
            try await workspace.write("a.txt", bytes: Data("stale".utf8), create: false, overwrite: true, expected: version)
            XCTFail("A stale edit should be rejected.")
        } catch let error as WorkspaceError {
            XCTAssertEqual(error.code, "modified")
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("external".utf8))
        try FileManager.default.createSymbolicLink(at: temp.appendingPathComponent("A/link"), withDestinationURL: temp)
        for path in ["../B", ".git/config", "link/A/a.txt"] {
            do {
                _ = try await workspace.read(path)
                XCTFail("Expected \(path) to be rejected.")
            } catch let error as WorkspaceError {
                XCTAssertEqual(error.code, "denied")
            }
        }
    }

    func testShellQuoting() throws {
        XCTAssertEqual(try Workspace.split("git commit -m \"two words\""), ["git", "commit", "-m", "two words"])
        XCTAssertEqual(try Workspace.split("cp a\\ b 'c d'"), ["cp", "a b", "c d"])
        XCTAssertThrowsError(try Workspace.split("echo 'unfinished"))
    }

    func testSharedGitCredentialScopeAndLegacyFallback() throws {
        let original = try httpsURL("https://github.com/owner/first.git")
        let sibling = try httpsURL("https://GitHub.com:443/owner/second.git")
        let otherHost = try httpsURL("https://github.com.example.test/owner/first.git")
        let otherPort = try httpsURL("https://github.com:8443/owner/first.git")
        let sharedAccount = "git:https-host:github.com"
        var keychain = ["git:\(original.absoluteString)": #"{"username":"legacy","token":"legacy-token"}"#]
        func load(_ remote: URL) -> String? { GitCredential.load(remote, read: { keychain[$0] })?.username }

        XCTAssertEqual(load(original), "legacy")
        XCTAssertNil(load(sibling))
        keychain[sharedAccount] = #"{"username":"shared","token":"shared-token"}"#
        XCTAssertEqual(load(original), "shared")
        XCTAssertEqual(load(sibling), "shared")
        XCTAssertNil(load(otherHost))
        XCTAssertNil(load(otherPort))
        keychain["git:https-host:github.com:8443"] = #"{"username":"other-port","token":"alt-token"}"#
        XCTAssertEqual(load(otherPort), "other-port")
        keychain[sharedAccount] = "null"
        XCTAssertNil(load(original))
        XCTAssertNil(load(sibling))
    }

    func testGitHostAcceptsHostAndPort() throws {
        XCTAssertEqual(try GitCredential.Host(" GitHub.com:443 ").address, "github.com")
        XCTAssertEqual(try GitCredential.Host("git.example.test:8443").address, "git.example.test:8443")
        XCTAssertEqual(try GitCredential.Host("[::1]:8443").address, "[::1]:8443")
        for invalid in ["", "https://github.com", "github.com/repo", "github.com?repo=one", "user@github.com"] {
            XCTAssertThrowsError(try GitCredential.Host(invalid), invalid)
        }
    }
}
