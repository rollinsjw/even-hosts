import Foundation

enum AgentStatus: Equatable {
    /// No LaunchAgent plist: the host won't start at login.
    case notInstalled
    /// Plist exists but the job isn't loaded (stopped by you; disabled until you start it again).
    case stopped
    case running(pid: Int32)
    /// Loaded but not running, usually crash-looping (e.g. Tailscale not up yet). launchd retries.
    case waiting(lastExit: String?)

    var isLoaded: Bool {
        switch self {
        case .running, .waiting: return true
        case .notInstalled, .stopped: return false
        }
    }

    var summary: String {
        switch self {
        case .notInstalled: return "Not a login service"
        case .stopped: return "Stopped"
        case .running(let pid): return "Running (PID \(pid))"
        case .waiting(let lastExit):
            return lastExit.map { "Not running, retrying (last exit: \($0))" } ?? "Starting…"
        }
    }

    var symbol: String {
        switch self {
        case .running: return "●"
        case .waiting: return "◐"
        case .stopped, .notInstalled: return "○"
        }
    }
}

enum LaunchAgent {
    static let labelPrefix = "io.github.rollinsjw.even-hosts."
    static let managerLabel = labelPrefix + "manager"
    static var domain: String { "gui/\(getuid())" }

    static func label(for stem: String) -> String { labelPrefix + "host." + stem }

    static func plistPath(_ label: String) -> String {
        Paths.launchAgentsDirectory + "/" + label + ".plist"
    }

    static func exists(_ label: String) -> Bool {
        FileManager.default.fileExists(atPath: plistPath(label))
    }

    static func write(label: String, contents: [String: Any]) throws {
        try FileManager.default.createDirectory(atPath: Paths.launchAgentsDirectory, withIntermediateDirectories: true)
        var plist = contents
        plist["Label"] = label
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: plistPath(label)), options: .atomic)
    }

    static func read(_ label: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: plistPath(label)) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func status(_ label: String) -> AgentStatus {
        guard exists(label) else { return .notInstalled }
        let result = Shell.run("/bin/launchctl", ["print", "\(domain)/\(label)"], timeout: 5)
        guard result.succeeded else { return .stopped }
        var pid: Int32?
        var lastExit: String?
        for rawLine in result.output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("pid = ") {
                pid = Int32(line.dropFirst("pid = ".count))
            } else if line.hasPrefix("last exit code = ") {
                lastExit = String(line.dropFirst("last exit code = ".count))
            }
        }
        if let pid { return .running(pid: pid) }
        return .waiting(lastExit: lastExit)
    }

    /// Loads the job now and re-enables it for future logins.
    @discardableResult
    static func start(_ label: String) -> CommandResult {
        Shell.run("/bin/launchctl", ["enable", "\(domain)/\(label)"])
        var result = CommandResult(status: -1, output: "")
        for _ in 0..<10 {
            result = Shell.run("/bin/launchctl", ["bootstrap", domain, plistPath(label)])
            if result.succeeded { return result }
            if status(label).isLoaded {
                return Shell.run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(label)"])
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return result
    }

    /// Unloads the job and disables it so it stays stopped across logins until started again.
    static func stop(_ label: String, disable: Bool = true) {
        Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        if disable {
            Shell.run("/bin/launchctl", ["disable", "\(domain)/\(label)"])
        }
        for _ in 0..<20 where status(label).isLoaded {
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    @discardableResult
    static func restart(_ label: String) -> CommandResult {
        guard status(label).isLoaded else { return start(label) }
        return Shell.run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(label)"])
    }

    static func remove(_ label: String) {
        stop(label, disable: false)
        Shell.run("/bin/launchctl", ["enable", "\(domain)/\(label)"])
        try? FileManager.default.removeItem(atPath: plistPath(label))
    }
}

struct PortListener {
    let pid: Int32
    let command: String

    static func on(port: Int) -> PortListener? {
        let result = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fp"], timeout: 5)
        guard let line = result.output.split(separator: "\n").first(where: { $0.hasPrefix("p") }),
              let pid = Int32(line.dropFirst()) else { return nil }
        let command = Shell.run("/bin/ps", ["-o", "command=", "-p", "\(pid)"], timeout: 5)
            .output.trimmingCharacters(in: .whitespacesAndNewlines)
        return PortListener(pid: pid, command: command)
    }
}
