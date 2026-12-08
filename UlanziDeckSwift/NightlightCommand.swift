import Foundation

nonisolated enum NightlightCommand {
    static func executableURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let inheritedDirectories = (environment["PATH"] ?? "").split(separator: ":")
            .map(String.init)
            .filter { $0.hasPrefix("/") }
        // Finder 启动的应用通常不继承终端的 Homebrew 路径。
        let directories = inheritedDirectories + [
            "/opt/homebrew/bin", "/usr/local/bin",
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent("bin").path,
        ]
        let fileManager = FileManager.default
        for directory in directories {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("nightlight")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
               !isDirectory.boolValue, fileManager.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    static func toggle(at executable: URL, completion: @escaping @Sendable (Int32) -> Void) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["toggle"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { process in
            completion(process.terminationStatus)
        }
        try process.run()
    }
}
