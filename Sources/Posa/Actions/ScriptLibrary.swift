import Foundation

/// The user's own scripts, run on the files of a shelf. Only executable files the user placed in
/// `~/Library/Application Scripts/dev.yark63.posa/` are listed; paths are passed as separate arguments, never through a shell.
public struct ScriptLibrary: Sendable {
    public let folder: URL

    public init(folder: URL = URL.libraryDirectory.appending(path: "Application Scripts/dev.yark63.posa")) {
        self.folder = folder
    }

    public func scripts() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isExecutableKey], options: [.skipsHiddenFiles]
        )) ?? []
        return urls.filter {
            let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey])
            return values?.isRegularFile == true && values?.isExecutable == true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    public func createFolder() throws {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
    }

    /// Holds no thread while the script works. Cancelling the task stops the script and what it launched.
    public static func run(_ script: URL, on files: [URL]) async throws {
        let process = Process()
        process.executableURL = script
        process.arguments = files.map(\.path)
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let running = RunningScript(process)
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { running.start($0) }
        } onCancel: {
            running.stop()
        }
        try Task.checkCancellation()
        guard status == 0 else { throw ScriptError(name: script.lastPathComponent, code: status) }
    }

    /// The task can be cancelled from any thread, even before the script has started.
    private final class RunningScript: @unchecked Sendable {
        private let process: Process
        private let lock = NSLock()
        private var isStopped = false

        init(_ process: Process) { self.process = process }

        func start(_ continuation: CheckedContinuation<Int32, any Error>) {
            lock.withLock {
                guard !isStopped else { return continuation.resume(throwing: CancellationError()) }
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        }

        /// Asks politely, then insists: a script may ignore the first signal.
        func stop() {
            lock.withLock { isStopped = true }
            send(SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { self.send(SIGKILL) }
        }

        private func send(_ signal: Int32) {
            guard process.isRunning else { return }
            let id = process.processIdentifier
            // macOS gives each script a group of its own, shared by the commands it launches
            kill(getpgid(id) == id ? -id : id, signal)
        }
    }

    public struct ScriptError: LocalizedError, Equatable {
        let name: String
        let code: Int32
        public var errorDescription: String? { "Le script « \(name) » s'est arrêté avec l'erreur \(code)." }
    }
}
