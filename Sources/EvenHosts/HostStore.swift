import AppKit
import Foundation

enum HostError: Error, CustomStringConvertible {
    case invalid(String)
    case failed(String)
    case portInUse(PortConflict)

    var description: String {
        switch self {
        case .invalid(let message), .failed(let message): return message
        case .portInUse(let conflict): return "Port \(conflict.port) is already in use by PID \(conflict.pid)."
        }
    }
}

struct PortConflict: Identifiable {
    let machine: Machine
    let stem: String
    let port: Int
    let pid: Int32
    let command: String

    var id: Int32 { pid }
    /// Only offer to stop processes that are clearly an Even Terminal server.
    var isEvenTerminal: Bool { command.contains("even-terminal") }
}

/// One Even Terminal server: a config file in ~/.even-terminal on some machine, plus an
/// optional login service (LaunchAgent on this Mac, systemd user unit on a remote).
struct Host: Identifiable {
    let machine: Machine
    /// Config file name without `.json`; `config` is Even Terminal's default config.
    let stem: String
    let configPath: String
    let settings: [String: Any]
    let profileDirectory: String?
    /// Whether the session list is limited to the project folder (see `SessionFilter`).
    let sessionFilter: Bool
    let status: AgentStatus

    var id: String { reference.value }
    var reference: HostReference { HostReference(machine: machine, stem: stem) }
    var label: String { LaunchAgent.label(for: stem) }
    var name: String { (settings["name"] as? String) ?? (stem == "config" ? "default" : stem) }
    var projectDirectory: String { (settings["cwd"] as? String) ?? "~" }
    var port: Int { (settings["port"] as? Int) ?? 3456 }
    var networkMode: String { ((settings["network"] as? [String: Any])?["mode"] as? String) ?? "loopback" }
    var approval: ApprovalLevel { ApprovalLevel.detect(settings) }
    /// Whether Even Terminal runs the `claude` on the host's PATH instead of the copy bundled with
    /// its Claude Agent SDK, which only changes when Even Terminal itself is updated.
    var useInstalledClaude: Bool { ((settings["claude"] as? [String: Any])?["useSystemCli"] as? Bool) ?? false }
    var tokenPath: String {
        stem == "config"
            ? (configPath as NSString).deletingLastPathComponent + "/token"
            : configPath + ".token"
    }
    var launchdLogPath: String { Paths.launchdLogDirectory + "/\(stem).log" }
}

struct HostDraft {
    var name = ""
    var projectDirectory = ""
    var profileDirectory: String?
    var port = 3456
    var networkMode = "tailscale"
    var approval = ApprovalLevel.edits
    var sessionFilter = true
    var useInstalledClaude = true
}

@MainActor
final class HostStore: ObservableObject {
    @Published private(set) var hosts: [Host] = []
    @Published private(set) var localProfiles: [ClaudeProfile] = [ClaudeProfile(label: "claude (default)", configDirectory: nil)]
    @Published private(set) var remotes: [RemoteMachine] = []
    @Published private(set) var toolchain: Toolchain?
    @Published private(set) var toolchainError: String?
    @Published private(set) var opensAtLogin = LaunchAgent.exists(LaunchAgent.managerLabel)

    private static let remotesKey = "remoteAliases"
    private var timer: Timer?
    private var ticks = 0
    private var probing = Set<String>()

    init() {
        remotes = (UserDefaults.standard.stringArray(forKey: Self.remotesKey) ?? []).map { RemoteMachine(alias: $0) }
        refresh(includeRemotes: true)
        Task {
            let result = await Task.detached { Toolchain.discover() }.value
            switch result {
            case .success(let toolchain): self.toolchain = toolchain
            case .failure(let error): self.toolchainError = error.description
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.ticks += 1
                self.refresh(includeRemotes: self.ticks % 6 == 0)
            }
        }
    }

    // MARK: - Lookup

    var machines: [Machine] { [.local] + remotes.map { .remote($0.alias) } }

    func hosts(on machine: Machine) -> [Host] { hosts.filter { $0.machine == machine } }

    func host(_ reference: HostReference) -> Host? {
        hosts.first { $0.machine == reference.machine && $0.stem == reference.stem }
    }

    func remote(_ alias: String) -> RemoteMachine? { remotes.first { $0.alias == alias } }

    func profiles(on machine: Machine) -> [ClaudeProfile] {
        switch machine {
        case .local: return localProfiles
        case .remote(let alias): return remote(alias)?.profiles ?? [ClaudeProfile(label: "claude (default)", configDirectory: nil)]
        }
    }

    func profileLabel(_ directory: String?, on machine: Machine) -> String {
        profiles(on: machine).first { $0.configDirectory == directory }?.label
            ?? directory.map(Paths.abbreviate) ?? "claude (default)"
    }

    func nextFreePort(on machine: Machine) -> Int {
        let used = Set(hosts(on: machine).map(\.port))
        var port = 3456
        while used.contains(port) { port += 1 }
        return port
    }

    // MARK: - Refresh

    func refresh(includeRemotes: Bool = true) {
        Task {
            let (local, profiles) = await Task.detached { (Self.loadHosts(), ProfileCatalog.load()) }.value
            self.hosts = local + self.hosts.filter { $0.machine != .local }
            self.localProfiles = profiles
            self.opensAtLogin = LaunchAgent.exists(LaunchAgent.managerLabel)
        }
        if includeRemotes {
            for remote in remotes {
                probe(remote.alias)
            }
        }
    }

    private func probe(_ alias: String) {
        guard !probing.contains(alias) else { return }
        probing.insert(alias)
        Task {
            let result = await Task.detached { RemoteAgent.call(alias, "probe", timeout: 60) }.value
            probing.remove(alias)
            guard let index = remotes.firstIndex(where: { $0.alias == alias }) else { return }
            switch result {
            case .success(let response):
                let (machine, remoteHosts) = RemoteAgent.machine(alias: alias, from: response)
                remotes[index] = machine
                hosts = hosts.filter { $0.machine != .remote(alias) } + remoteHosts
            case .failure(let error):
                remotes[index].reachable = false
                remotes[index].error = error.description
            }
        }
    }

    nonisolated static func loadHosts() -> [Host] {
        let directory = Paths.evenTerminalDirectory
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return files.filter { $0.hasSuffix(".json") }.sorted().compactMap { file -> Host? in
            let path = directory + "/" + file
            guard let data = FileManager.default.contents(atPath: path),
                  let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  settings["version"] != nil else { return nil }
            let stem = String(file.dropLast(".json".count))
            let label = LaunchAgent.label(for: stem)
            let environment = LaunchAgent.read(label)?["EnvironmentVariables"] as? [String: String]
            return Host(
                machine: .local,
                stem: stem,
                configPath: path,
                settings: settings,
                profileDirectory: environment?["CLAUDE_CONFIG_DIR"],
                sessionFilter: environment?[SessionFilter.folderVariable] != nil,
                status: LaunchAgent.status(label)
            )
        }
    }

    // MARK: - Remote machines

    func addRemote(_ alias: String) {
        let alias = alias.trimmingCharacters(in: .whitespaces)
        guard !alias.isEmpty, remote(alias) == nil else { return }
        remotes.append(RemoteMachine(alias: alias))
        UserDefaults.standard.set(remotes.map(\.alias), forKey: Self.remotesKey)
        probe(alias)
    }

    /// Stops managing the machine here. Its hosts keep running there.
    func forgetRemote(_ alias: String) {
        remotes.removeAll { $0.alias == alias }
        hosts.removeAll { $0.machine == .remote(alias) }
        UserDefaults.standard.set(remotes.map(\.alias), forKey: Self.remotesKey)
    }

    // MARK: - Actions

    func save(_ draft: HostDraft, on machine: Machine, existingStem: String?) async -> Result<String, HostError> {
        let existing = existingStem.flatMap { host(HostReference(machine: machine, stem: $0)) }
        let others = hosts(on: machine).filter { $0.stem != existingStem }
        let result: Result<String, HostError>
        switch machine {
        case .local:
            guard let toolchain else {
                return .failure(.failed(toolchainError ?? "Still looking for even-terminal. Try again in a moment."))
            }
            result = await Task.detached {
                Self.write(draft, existing: existing, others: others, toolchain: toolchain)
            }.value
        case .remote(let alias):
            let home = remote(alias)?.home ?? "~"
            result = await Task.detached {
                Self.writeRemote(draft, alias: alias, home: home, existing: existing, others: others)
            }.value
        }
        refresh(machine)
        return result
    }

    func start(_ host: Host) async -> Result<Void, HostError> {
        let result: Result<Void, HostError>
        switch host.machine {
        case .local:
            result = await Task.detached { Self.startChecked(host) }.value
        case .remote(let alias):
            result = await Task.detached { RemoteAgent.call(alias, "start", ["stem": host.stem]).map { _ in () } }.value
        }
        refresh(host.machine)
        return result
    }

    func restart(_ host: Host) async -> Result<Void, HostError> {
        let result: Result<Void, HostError>
        switch host.machine {
        case .local:
            let label = host.label
            result = await Task.detached { () -> Result<Void, HostError> in
                let output = LaunchAgent.restart(label)
                return output.succeeded ? .success(()) : .failure(.failed(output.output))
            }.value
        case .remote(let alias):
            result = await Task.detached { RemoteAgent.call(alias, "restart", ["stem": host.stem]).map { _ in () } }.value
        }
        refresh(host.machine)
        return result
    }

    func stop(_ host: Host) async {
        switch host.machine {
        case .local:
            let label = host.label
            await Task.detached { LaunchAgent.stop(label) }.value
        case .remote(let alias):
            _ = await Task.detached { RemoteAgent.call(alias, "stop", ["stem": host.stem]) }.value
        }
        refresh(host.machine)
    }

    func removeService(_ host: Host, trashConfig: Bool) async {
        switch host.machine {
        case .local:
            await Task.detached {
                LaunchAgent.remove(host.label)
                if trashConfig {
                    for path in [host.configPath, host.tokenPath] where FileManager.default.fileExists(atPath: path) {
                        try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                    }
                }
            }.value
        case .remote(let alias):
            _ = await Task.detached {
                RemoteAgent.call(alias, "remove", ["stem": host.stem, "trash": trashConfig])
            }.value
        }
        refresh(host.machine)
    }

    /// Sends SIGTERM to the Even Terminal process holding the host's port (one started by hand),
    /// waits for the port to free up, then starts the host's service.
    func stopConflictAndStart(_ conflict: PortConflict) async -> Result<Void, HostError> {
        let result: Result<Void, HostError>
        switch conflict.machine {
        case .local:
            await Task.detached { Self.terminateAndWait(conflict) }.value
            guard let host = host(HostReference(machine: .local, stem: conflict.stem)) else {
                return .failure(.failed("Unknown host \(conflict.stem)"))
            }
            result = await Task.detached { Self.startChecked(host) }.value
        case .remote(let alias):
            result = await Task.detached {
                RemoteAgent.call(alias, "stop_conflict", [
                    "stem": conflict.stem, "pid": Int(conflict.pid), "port": conflict.port,
                ]).map { _ in () }
            }.value
        }
        refresh(conflict.machine)
        return result
    }

    func pairingLink(_ reference: HostReference) async -> Result<URL, HostError> {
        switch reference.machine {
        case .local:
            guard let host = host(reference) else { return .failure(.failed("Unknown host \(reference.stem)")) }
            let tailscale = toolchain?.tailscale
            return await Task.detached { Pairing.link(for: host, tailscale: tailscale) }.value
        case .remote(let alias):
            let stem = reference.stem
            return await Task.detached { () -> Result<URL, HostError> in
                RemoteAgent.call(alias, "pairing", ["stem": stem]).flatMap { response in
                    guard let text = response["url"] as? String, let url = URL(string: text) else {
                        return .failure(.failed("\(alias) returned no pairing link."))
                    }
                    return .success(url)
                }
            }.value
        }
    }

    func setOpensAtLogin(_ enabled: Bool) {
        if enabled, let executable = Bundle.main.executablePath {
            try? LaunchAgent.write(label: LaunchAgent.managerLabel, contents: [
                "ProgramArguments": [executable],
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua",
                "ProcessType": "Interactive",
            ])
        } else {
            // Don't boot it out: if launchd started this process, that would quit the app.
            try? FileManager.default.removeItem(atPath: LaunchAgent.plistPath(LaunchAgent.managerLabel))
        }
        opensAtLogin = LaunchAgent.exists(LaunchAgent.managerLabel)
    }

    private func refresh(_ machine: Machine) {
        switch machine {
        case .local: refresh(includeRemotes: false)
        case .remote(let alias): probe(alias)
        }
    }

    // MARK: - Shared config building (off the main actor)

    /// Validates the draft and returns the host's stem.
    nonisolated private static func validate(_ draft: HostDraft, existing: Host?, others: [Host]) -> Result<String, HostError> {
        let name = draft.name.trimmingCharacters(in: .whitespaces).lowercased()
        if existing == nil {
            guard name.range(of: #"^[a-z0-9][a-z0-9-]{0,30}$"#, options: .regularExpression) != nil else {
                return .failure(.invalid("Use lowercase letters, numbers and dashes for the name."))
            }
            guard name != "config", !others.contains(where: { $0.stem == name }) else {
                return .failure(.invalid("A host named \(name) already exists on this machine."))
            }
        }
        guard !draft.projectDirectory.isEmpty else {
            return .failure(.invalid("Choose a project folder."))
        }
        guard (1024...65535).contains(draft.port) else {
            return .failure(.invalid("Use a port between 1024 and 65535."))
        }
        if let clash = others.first(where: { $0.port == draft.port }) {
            return .failure(.invalid("Port \(draft.port) is already assigned to \(clash.name)."))
        }
        return .success(existing?.stem ?? name)
    }

    nonisolated private static func settings(
        for draft: HostDraft, stem: String, existing: Host?, evenTerminalDirectory: String
    ) -> [String: Any] {
        var settings = existing?.settings ?? [
            "version": 2,
            "host": "127.0.0.1",
            "logLevel": "info",
            "provider": "claude",
            "logDir": evenTerminalDirectory + "/logs-\(stem)",
            "codex": ["lazyStart": true],
        ]
        settings["name"] = existing?.settings["name"] ?? stem
        settings["cwd"] = draft.projectDirectory
        settings["port"] = draft.port
        if existing?.networkMode != draft.networkMode {
            settings["network"] = ["mode": draft.networkMode]
        }
        draft.approval.apply(to: &settings)
        var claude = (settings["claude"] as? [String: Any]) ?? [:]
        claude["useSystemCli"] = draft.useInstalledClaude ? true : nil
        settings["claude"] = claude.isEmpty ? nil : claude
        return settings
    }

    nonisolated static func writeRemote(
        _ draft: HostDraft, alias: String, home: String, existing: Host?, others: [Host]
    ) -> Result<String, HostError> {
        validate(draft, existing: existing, others: others).flatMap { stem in
            let settings = settings(for: draft, stem: stem, existing: existing, evenTerminalDirectory: home + "/.even-terminal")
            var payload: [String: Any] = ["stem": stem, "settings": settings]
            if let profile = draft.profileDirectory {
                payload["profile_dir"] = profile
            }
            if draft.sessionFilter {
                payload["session_filter"] = [
                    "files": SessionFilter.files,
                    "node_options": SessionFilter.nodeOptions(evenTerminalDirectory: home + "/.even-terminal"),
                ]
            }
            return RemoteAgent.call(alias, "save", payload, timeout: 60).map { _ in stem }
        }
    }

    // MARK: - Local file work (off the main actor)

    nonisolated static func write(
        _ draft: HostDraft,
        existing: Host?,
        others: [Host],
        toolchain: Toolchain
    ) -> Result<String, HostError> {
        let stem: String
        switch validate(draft, existing: existing, others: others) {
        case .success(let validated): stem = validated
        case .failure(let error): return .failure(error)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: draft.projectDirectory, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(.invalid("Choose a project folder that exists."))
        }
        if existing == nil, FileManager.default.fileExists(atPath: Paths.evenTerminalDirectory + "/\(stem).json") {
            return .failure(.invalid("A host named \(stem) already exists."))
        }

        let configPath = existing?.configPath ?? Paths.evenTerminalDirectory + "/\(stem).json"
        let settings = settings(for: draft, stem: stem, existing: existing, evenTerminalDirectory: Paths.evenTerminalDirectory)

        do {
            try FileManager.default.createDirectory(
                atPath: Paths.evenTerminalDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(
                atPath: Paths.launchdLogDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            var data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .withoutEscapingSlashes])
            data.append(contentsOf: Array("\n".utf8))
            try data.write(to: URL(fileURLWithPath: configPath), options: .atomic)

            var environment = [
                "PATH": toolchain.searchPath,
                "HOME": Paths.home,
                "NO_COLOR": "1",
            ]
            if let profile = draft.profileDirectory {
                environment["CLAUDE_CONFIG_DIR"] = profile
            }
            if draft.sessionFilter {
                try SessionFilter.installLocally()
                environment["NODE_OPTIONS"] = SessionFilter.nodeOptions(evenTerminalDirectory: Paths.evenTerminalDirectory)
                environment[SessionFilter.folderVariable] = draft.projectDirectory
            }
            let label = LaunchAgent.label(for: stem)
            let wasLoaded = LaunchAgent.status(label).isLoaded
            try LaunchAgent.write(label: label, contents: [
                "ProgramArguments": [toolchain.node, toolchain.evenTerminalScript, "--config", configPath, "start"],
                "EnvironmentVariables": environment,
                "RunAtLoad": true,
                "KeepAlive": true,
                "ThrottleInterval": 15,
                "ProcessType": "Interactive",
                "StandardOutPath": Paths.launchdLogDirectory + "/\(stem).log",
                "StandardErrorPath": Paths.launchdLogDirectory + "/\(stem).log",
            ])
            if wasLoaded {
                // Environment changes only take effect on a fresh load.
                LaunchAgent.stop(label, disable: false)
            }
        } catch {
            return .failure(.failed("Couldn't save \(stem): \(error.localizedDescription)"))
        }

        guard let host = loadHosts().first(where: { $0.stem == stem }) else {
            return .failure(.failed("Saved \(stem) but couldn't read it back."))
        }
        return startChecked(host).map { stem }
    }

    nonisolated private static func startChecked(_ host: Host) -> Result<Void, HostError> {
        if let listener = PortListener.on(port: host.port) {
            if case .running(let pid) = host.status, pid == listener.pid {
                return .success(())
            }
            return .failure(.portInUse(PortConflict(
                machine: .local, stem: host.stem, port: host.port, pid: listener.pid, command: listener.command)))
        }
        let result = LaunchAgent.start(host.label)
        guard result.succeeded else {
            return .failure(.failed("launchctl couldn't start \(host.name): \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        return .success(())
    }

    nonisolated private static func terminateAndWait(_ conflict: PortConflict) {
        kill(conflict.pid, SIGTERM)
        for _ in 0..<20 where PortListener.on(port: conflict.port) != nil {
            Thread.sleep(forTimeInterval: 0.25)
        }
    }
}
