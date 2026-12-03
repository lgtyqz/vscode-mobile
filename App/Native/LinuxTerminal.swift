import Foundation

actor LinuxTerminal {
    static let shared = LinuxTerminal()
    private var session: UUID?
    #if arch(arm64)
    private var rootData: URL?
    private var commandID: UUID?
    private var codexID: UUID?
    private let socketPrefix = FileManager.default.temporaryDirectory.appendingPathComponent("mw-linux").path
    private var codexResources: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("CodexCLI", isDirectory: true)
    }
    #endif

    private init() {}

    func start(_ id: UUID, project: URL, columns: UInt16, rows: UInt16) throws {
        #if arch(arm64)
        try Task.checkCancellation()
        guard session == nil else { throw WorkspaceError("The previous Linux terminal is still closing.") }
        let root = try prepareRoot()
        try Task.checkCancellation()
        let resources = codexResources.flatMap { directory in
            FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("codex").path) ? directory.path : nil
        }
        let result = mw_linux_start(root.path, project.path, socketPrefix, resources, columns, rows)
        guard result == 0 else {
            throw WorkspaceError("Could not start the Alpine shell (Linux error \(-result)).")
        }
        session = id
        #else
        throw WorkspaceError("The Linux terminal requires an ARM64 iPhone or simulator.")
        #endif
    }

    func read(_ id: UUID) throws -> (data: String, exitCode: Int32?) {
        try requireSession(id)
        #if arch(arm64)
        var exitCode: Int32 = -1
        var bytes = Data(count: 32 * 1024)
        let count = bytes.withUnsafeMutableBytes { buffer in
            mw_linux_read(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, &exitCode)
        }
        bytes.count = count
        return (bytes.base64EncodedString(), exitCode < 0 ? nil : exitCode)
        #else
        return ("", 1)
        #endif
    }

    func write(_ id: UUID, data: Data) throws -> Int32 {
        try requireSession(id)
        #if arch(arm64)
        guard !data.isEmpty else { return 0 }
        let written = data.withUnsafeBytes { buffer in
            mw_linux_write(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
        }
        guard written >= 0 else { throw WorkspaceError("Linux terminal write failed (Linux error \(-written)).") }
        return written
        #else
        return 0
        #endif
    }

    func resize(_ id: UUID, columns: UInt16, rows: UInt16) throws {
        try requireSession(id)
        #if arch(arm64)
        mw_linux_resize(columns, rows)
        #endif
    }

    func close(_ id: UUID) {
        guard session == id else { return }
        #if arch(arm64)
        mw_linux_close()
        #endif
        session = nil
    }

    func run(_ command: String, in project: URL) async throws -> CommandResult {
        #if arch(arm64)
        try Task.checkCancellation()
        guard commandID == nil else { throw WorkspaceError("Another Codex shell command is still running.") }
        let root = try prepareRoot()
        try Task.checkCancellation()
        let started = mw_linux_command_start(root.path, project.path, socketPrefix, command)
        guard started == 0 else {
            throw WorkspaceError("Could not start the Alpine command (Linux error \(-started)).")
        }
        let id = UUID()
        commandID = id
        defer { if commandID == id { closeCommand() } }
        let outputLimit = 22_000
        var output = Data()
        var truncated = false
        var buffer = Data(count: 32 * 1024)
        while commandID == id {
            try Task.checkCancellation()
            var exitCode: Int32 = -1
            let count = buffer.withUnsafeMutableBytes { bytes in
                mw_linux_command_read(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &exitCode)
            }
            guard count >= 0 else {
                throw WorkspaceError("Could not read Alpine command output (Linux error \(-count)).")
            }
            if count > 0 {
                output.append(buffer.prefix(Int(count)))
            }
            if output.count > outputLimit {
                output.removeFirst(output.count - outputLimit)
                truncated = true
            }
            if exitCode >= 0 {
                var text = String(decoding: output, as: UTF8.self)
                if truncated { text = "[Earlier output truncated.]\n" + text }
                return CommandResult(output: text, status: exitCode)
            }
            try await Task.sleep(nanoseconds: count == 0 ? 50_000_000 : 10_000_000)
        }
        throw CancellationError()
        #else
        throw WorkspaceError("The Linux terminal requires an ARM64 iPhone or simulator.")
        #endif
    }

    func withCodexServer<T: Sendable>(in project: URL, apiKey: Bool = false,
                                      operation: @Sendable (UUID) async throws -> T) async throws -> T {
        #if arch(arm64)
        try Task.checkCancellation()
        guard codexID == nil else { throw WorkspaceError("Another Codex App Server connection is still running.") }
        guard let resources = codexResources else {
            throw WorkspaceError("Could not locate the installed app’s resources.")
        }
        let binary = resources.appendingPathComponent("codex").path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: binary, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw WorkspaceError("CodexCLI/codex is missing from the installed app bundle. Rebuild and redeploy Mobile Workspace.")
        }
        guard FileManager.default.isReadableFile(atPath: binary) else {
            throw WorkspaceError("CodexCLI/codex is in the installed app bundle, but Mobile Workspace cannot read it.")
        }
        let root = try prepareRoot()
        try Task.checkCancellation()
        let started = mw_linux_codex_start(root.path, project.path, socketPrefix, resources.path, apiKey ? 1 : 0)
        guard started == 0 else {
            throw WorkspaceError("Could not start Codex App Server (Linux error \(-started)).")
        }
        let id = UUID()
        codexID = id
        defer { if codexID == id { closeCodex() } }
        return try await operation(id)
        #else
        throw WorkspaceError("Codex App Server requires an ARM64 iPhone or simulator.")
        #endif
    }

    func writeCodex(_ data: Data, to id: UUID) async throws {
        #if arch(arm64)
        var offset = 0
        let deadline = ContinuousClock.now + .seconds(3)
        while offset < data.count {
            try Task.checkCancellation()
            guard codexID == id else { throw CancellationError() }
            let written = data.withUnsafeBytes { bytes in
                let buffer = bytes.bindMemory(to: UInt8.self)
                return mw_linux_codex_write(buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
            }
            guard written >= 0 else { throw WorkspaceError("Codex App Server closed its input.") }
            if written == 0 {
                guard ContinuousClock.now < deadline else { throw WorkspaceError("Codex App Server did not accept input.") }
                try await Task.sleep(for: .milliseconds(25))
            }
            offset += Int(written)
        }
        #else
        throw WorkspaceError("Codex App Server requires an ARM64 iPhone or simulator.")
        #endif
    }

    func readCodex(_ id: UUID) throws -> (Data, Int32?) {
        #if arch(arm64)
        try Task.checkCancellation()
        guard codexID == id else { throw CancellationError() }
        var bytes = Data(count: 32 * 1024)
        var status: Int32 = -1
        let count = bytes.withUnsafeMutableBytes { buffer in
            mw_linux_codex_read(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, &status)
        }
        guard count >= 0 else { throw WorkspaceError("Could not read Codex App Server output (Linux error \(-count)).") }
        bytes.count = Int(count)
        return (bytes, status >= 0 ? status : nil)
        #else
        throw WorkspaceError("Codex App Server requires an ARM64 iPhone or simulator.")
        #endif
    }

    func cancelCommand() {
        #if arch(arm64)
        closeCommand()
        closeCodex()
        #endif
    }

    #if arch(arm64)
    private func closeCommand() {
        guard commandID != nil else { return }
        mw_linux_command_close()
        commandID = nil
    }

    private func closeCodex() {
        guard codexID != nil else { return }
        mw_linux_codex_close()
        codexID = nil
    }
    #endif

    private func requireSession(_ id: UUID) throws {
        guard session == id else { throw WorkspaceError("The Linux terminal session has ended.", "missing") }
    }

    #if arch(arm64)
    private func prepareRoot() throws -> URL {
        if let rootData { return rootData }
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        var runtime = support.appendingPathComponent("Linux", isDirectory: true)
        try files.createDirectory(at: runtime, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try runtime.setResourceValues(resourceValues)
        let root = runtime.appendingPathComponent("alpine-aarch64", isDirectory: true)
        if !files.fileExists(atPath: root.path) {
            guard let archive = Bundle.main.url(forResource: "Alpine-rootfs", withExtension: "tar.gz") else {
                throw WorkspaceError("The Alpine filesystem is missing from this build. Run scripts/build-linuxkit.sh.")
            }
            let stage = runtime.appendingPathComponent(".import-\(UUID())", isDirectory: true)
            defer { try? files.removeItem(at: stage) }
            var error = [CChar](repeating: 0, count: 512)
            let result = mw_linux_import(archive.path, stage.path, &error, error.count)
            guard result == 0 else { throw WorkspaceError("Could not prepare Alpine. \(String(cString: error))") }
            try files.moveItem(at: stage, to: root)
        }
        let data = root.appendingPathComponent("data", isDirectory: true)
        rootData = data
        return data
    }
    #endif
}
