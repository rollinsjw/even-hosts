import Foundation

struct CommandResult {
    let status: Int32
    let output: String

    var succeeded: Bool { status == 0 }
}

enum Shell {
    /// Runs a program and returns its combined stdout/stderr. Output goes to a temp file rather
    /// than a pipe, so a login shell that leaves background children holding the pipe can't hang us.
    @discardableResult
    static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String]? = nil,
        input: String? = nil,
        timeout: TimeInterval = 20
    ) -> CommandResult {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("even-hosts-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: outputURL) else {
            return CommandResult(status: -1, output: "Could not create a temporary output file")
        }
        let inputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("even-hosts-\(UUID().uuidString).in")
        if let input {
            FileManager.default.createFile(
                atPath: inputURL.path, contents: Data(input.utf8), attributes: [.posixPermissions: 0o600])
        }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: inputURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        process.standardInput = input != nil
            ? FileHandle(forReadingAtPath: inputURL.path) ?? FileHandle.nullDevice
            : FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return CommandResult(status: -1, output: error.localizedDescription)
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 2)
            return CommandResult(status: -2, output: "\(executable) timed out")
        }
        let output = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
        return CommandResult(status: process.terminationStatus, output: output)
    }
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let evenTerminalDirectory = home + "/.even-terminal"
    static let launchdLogDirectory = evenTerminalDirectory + "/logs-launchd"
    static let launchAgentsDirectory = home + "/Library/LaunchAgents"

    static func expandTilde(_ path: String) -> String {
        var expanded = path
        for prefix in ["${HOME}", "$HOME", "~"] where expanded.hasPrefix(prefix) {
            expanded = home + expanded.dropFirst(prefix.count)
            break
        }
        return (expanded as NSString).standardizingPath
    }

    static func abbreviate(_ path: String) -> String {
        path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
