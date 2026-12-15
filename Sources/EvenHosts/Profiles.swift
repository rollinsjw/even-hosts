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
        pattern: #"^\s*alias\s+([A-Za-z0-9_.-]+)=['"]?CLAUDE_CONFIG_DIR=['"]?([^\s'"]+)['"]?\s+claude\b"#,
        options: [.anchorsMatchLines]
    )

    /// The default profile, then every `alias x="CLAUDE_CONFIG_DIR=... claude"` in your shell
    /// files, then any other `~/.claude-*` directory that looks like a Claude Code config.
    static func load() -> [ClaudeProfile] {
        var profiles = [ClaudeProfile(label: "claude (default)", configDirectory: nil)]
        var seen = Set<String>()

        for file in shellFiles {
            guard let text = try? String(contentsOfFile: Paths.home + "/" + file, encoding: .utf8) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in aliasPattern.matches(in: text, range: range) {
                guard let nameRange = Range(match.range(at: 1), in: text),
                      let directoryRange = Range(match.range(at: 2), in: text) else { continue }
                let directory = Paths.expandTilde(String(text[directoryRange]))
                guard !seen.contains(directory) else { continue }
                seen.insert(directory)
                profiles.append(ClaudeProfile(label: String(text[nameRange]), configDirectory: directory))
            }
        }

        let entries = (try? FileManager.default.contentsOfDirectory(atPath: Paths.home)) ?? []
        for entry in entries.sorted() where entry.hasPrefix(".claude-") {
            let directory = Paths.home + "/" + entry
            let looksLikeConfig = ["settings.json", "projects"].contains {
                FileManager.default.fileExists(atPath: directory + "/" + $0)
            }
            guard looksLikeConfig, !seen.contains(directory) else { continue }
            seen.insert(directory)
            profiles.append(ClaudeProfile(label: Paths.abbreviate(directory), configDirectory: directory))
        }
        return profiles
    }
}
