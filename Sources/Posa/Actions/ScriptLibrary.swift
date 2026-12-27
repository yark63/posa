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

    /// Blocks until the script ends: call it away from the main thread.
    public static func run(_ script: URL, on files: [URL]) throws {
        let process = Process()
        process.executableURL = script
        process.arguments = files.map(\.path)
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ScriptError(name: script.lastPathComponent, code: process.terminationStatus)
        }
    }

    public struct ScriptError: LocalizedError, Equatable {
        let name: String
        let code: Int32
        public var errorDescription: String? { "Le script « \(name) » s'est arrêté avec l'erreur \(code)." }
    }
}
