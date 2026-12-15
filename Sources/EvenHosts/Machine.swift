import Foundation

/// Where a host runs: this Mac (launchd) or an SSH host (systemd user units).
enum Machine: Hashable {
    case local
    case remote(String)

    var key: String {
        switch self {
        case .local: return "local"
        case .remote(let alias): return alias
        }
    }

    var title: String {
        switch self {
        case .local: return "This Mac"
        case .remote(let alias): return alias
        }
    }

    init(key: String) {
        self = key == "local" ? .local : .remote(key)
    }
}

/// Window value for a host: `"<machine key>/<stem>"`, with an empty stem for a new host.
struct HostReference {
    let machine: Machine
    let stem: String

    init(machine: Machine, stem: String) {
        self.machine = machine
        self.stem = stem
    }

    init(_ value: String) {
        let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        machine = Machine(key: parts.first.map(String.init).flatMap { $0.isEmpty ? nil : $0 } ?? "local")
        stem = parts.count > 1 ? String(parts[1]) : ""
    }

    var value: String { machine.key + "/" + stem }
}

/// What we last learned about an SSH host.
struct RemoteMachine: Identifiable {
    let alias: String
    /// `nil` while the first probe is running.
    var reachable: Bool?
    var error: String?
    var home = "~"
    /// e.g. "Fedora Linux 43 (Workstation Edition)", "Ubuntu 24.04.1 LTS", "macOS 15.5".
    var osName = ""
    var isMac = false
    /// "boot" (systemd with lingering) or "login" (macOS, or systemd without lingering).
    var startsAt = "boot"
    var profiles: [ClaudeProfile] = [ClaudeProfile(label: "claude (default)", configDirectory: nil)]
    var repositories: [String] = []
    var logCommands: [String: String] = [:]

    var startsAtBoot: Bool { startsAt == "boot" }

    var id: String { alias }
}

enum SSHConfig {
    /// Concrete `Host` names from ~/.ssh/config and the files it commonly includes.
    static func hostAliases() -> [String] {
        let directory = Paths.home + "/.ssh"
        var files = [directory + "/config"]
        let included = (try? FileManager.default.contentsOfDirectory(atPath: directory + "/config.d")) ?? []
        files += included.sorted().map { directory + "/config.d/" + $0 }
        var aliases: [String] = []
        for file in files {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let words = line.split(whereSeparator: \.isWhitespace)
                guard words.first?.lowercased() == "host" else { continue }
                for word in words.dropFirst() where !word.contains("*") && !word.contains("?") && !word.hasPrefix("!") {
                    let alias = String(word)
                    if !aliases.contains(alias) {
                        aliases.append(alias)
                    }
                }
            }
        }
        return aliases
    }
}
