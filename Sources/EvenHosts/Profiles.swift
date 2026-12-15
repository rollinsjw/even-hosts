import Foundation

/// A Claude Code account, identified by its config directory. `nil` means the default `~/.claude`.
struct ClaudeProfile: Identifiable, Hashable {
    let label: String
    let configDirectory: String?

    var id: String { configDirectory ?? "" }
}

enum ProfileCatalog {
    private static let shellFiles = [".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".aliases"]
    private static let aliasPattern = try! NSRegularExpression(
        pattern: #"^\s*alias\s+([A-Za-z0-9_.-]+)=(['"])(.*)\2\s*$"#,
        options: [.anchorsMatchLines]
    )
    private static let claudeWord = try! NSRegularExpression(pattern: #"\bclaude\b"#)
    private static let configDirectory = try! NSRegularExpression(pattern: #"CLAUDE_CONFIG_DIR=([^\s'"]+)"#)

    /// Aliases that run `claude` with a config directory, grouped by directory. Matches the same
    /// forms as the remote helper: `CLAUDE_CONFIG_DIR=~/.x claude`, `… command claude`,
    /// `env CLAUDE_CONFIG_DIR=~/.x claude`, and `env -u CLAUDE_CONFIG_DIR claude` (the default).
    /// Then any other `~/.claude-*` directory that looks like a Claude Code config.
    static func load() -> [ClaudeProfile] {
        var namesByDirectory: [String: [String]] = ["": []]
        var order = [""]

        for file in shellFiles {
            guard let text = try? String(contentsOfFile: Paths.home + "/" + file, encoding: .utf8) else { continue }
            for match in aliasPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let nameRange = Range(match.range(at: 1), in: text),
                      let bodyRange = Range(match.range(at: 3), in: text) else { continue }
                let name = String(text[nameRange])
                let body = String(text[bodyRange])
                let bodyNSRange = NSRange(body.startIndex..., in: body)
                guard claudeWord.firstMatch(in: body, range: bodyNSRange) != nil else { continue }
                let key: String
                if let directoryMatch = configDirectory.firstMatch(in: body, range: bodyNSRange),
                   let directoryRange = Range(directoryMatch.range(at: 1), in: body) {
                    key = Paths.expandTilde(String(body[directoryRange]))
                } else if body.contains("-u CLAUDE_CONFIG_DIR") {
                    key = ""
                } else {
                    continue
                }
                if namesByDirectory[key] == nil {
                    namesByDirectory[key] = []
                    order.append(key)
                }
                if !(namesByDirectory[key]?.contains(name) ?? false) {
                    namesByDirectory[key]?.append(name)
                }
            }
        }

        let entries = (try? FileManager.default.contentsOfDirectory(atPath: Paths.home)) ?? []
        for entry in entries.sorted() where entry.hasPrefix(".claude-") {
            let directory = Paths.home + "/" + entry
            let looksLikeConfig = ["settings.json", "projects"].contains {
                FileManager.default.fileExists(atPath: directory + "/" + $0)
            }
            guard looksLikeConfig, namesByDirectory[directory] == nil else { continue }
            namesByDirectory[directory] = []
            order.append(directory)
        }

        return order.map { key in
            let names = (namesByDirectory[key] ?? []).joined(separator: ", ")
            if key.isEmpty {
                return ClaudeProfile(label: names.isEmpty ? "claude (default)" : "\(names) (default)", configDirectory: nil)
            }
            return ClaudeProfile(label: names.isEmpty ? Paths.abbreviate(key) : names, configDirectory: key)
        }
    }
}
