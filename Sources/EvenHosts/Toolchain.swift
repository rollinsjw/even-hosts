import Foundation

/// The executables a host's LaunchAgent needs. launchd starts jobs with a bare PATH and no nvm,
/// so we resolve absolute paths once from an interactive login shell.
struct Toolchain {
    let node: String
    let evenTerminalScript: String
    let claude: String?
    let tailscale: String?

    var searchPath: String {
        var directories: [String] = []
        for tool in [node, claude, tailscale].compactMap({ $0 }) {
            let directory = (tool as NSString).deletingLastPathComponent
            if !directories.contains(directory) {
                directories.append(directory)
            }
        }
        for directory in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        where !directories.contains(directory) {
            directories.append(directory)
        }
        return directories.joined(separator: ":")
    }

    static func discover() -> Result<Toolchain, HostError> {
        let script = """
        print -r -- "@@ET=$(whence -p even-terminal)"
        print -r -- "@@NODE=$(whence -p node)"
        print -r -- "@@CLAUDE=$(whence -p claude)"
        print -r -- "@@TS=$(whence -p tailscale)"
        """
        let result = Shell.run("/bin/zsh", ["-lic", script], timeout: 30)
        var found: [String: String] = [:]
        for line in result.output.split(separator: "\n") where line.hasPrefix("@@") {
            let parts = line.dropFirst(2).split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                found[String(parts[0])] = String(parts[1])
            }
        }
        guard let evenTerminal = found["ET"], !evenTerminal.isEmpty else {
            return .failure(.failed("even-terminal isn't on your zsh PATH. Install it with npm install -g @evenrealities/even-terminal."))
        }
        guard let node = found["NODE"], !node.isEmpty else {
            return .failure(.failed("node isn't on your zsh PATH."))
        }
        let resolvedScript = URL(fileURLWithPath: evenTerminal).resolvingSymlinksInPath().path
        var tailscale = found["TS"].flatMap { $0.isEmpty ? nil : $0 }
        let appTailscale = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        if tailscale == nil, FileManager.default.isExecutableFile(atPath: appTailscale) {
            tailscale = appTailscale
        }
        return .success(Toolchain(
            node: node,
            evenTerminalScript: resolvedScript,
            claude: found["CLAUDE"].flatMap { $0.isEmpty ? nil : $0 },
            tailscale: tailscale
        ))
    }
}
