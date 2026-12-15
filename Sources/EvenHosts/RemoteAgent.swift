import Foundation

/// Runs Even Hosts commands on an SSH host by piping a Python script to `ssh <alias> python3 -`.
/// On Linux (Ubuntu, Fedora, …) hosts are systemd user units
/// (`~/.config/systemd/user/even-hosts-<stem>.service`), which start at boot when lingering is on.
/// On macOS they are LaunchAgents, which start when the user logs in on that Mac.
enum RemoteAgent {
    /// Runs the script with python3, or reports cleanly when python3 is missing.
    private static let remoteCommand =
        #"command -v python3 >/dev/null 2>&1 || { echo '@@RESULT {"error": "python3 is not installed on this machine."}'; exit 0; }; exec python3 -"#

    static func call(
        _ alias: String,
        _ command: String,
        _ payload: [String: Any] = [:],
        timeout: TimeInterval = 45
    ) -> Result<[String: Any], HostError> {
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload) else {
            return .failure(.failed("Couldn't encode the request for \(alias)."))
        }
        let header = """
        COMMAND = \(pythonString(command))
        PAYLOAD_B64 = \(pythonString(payloadData.base64EncodedString()))

        """
        let result = Shell.run(
            "/usr/bin/ssh",
            ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=10", alias, "sh", "-c", TerminalLauncher.quote(remoteCommand)],
            input: header + script,
            timeout: timeout
        )
        guard let line = result.output.split(separator: "\n").last(where: { $0.hasPrefix("@@RESULT ") }),
              let data = line.dropFirst("@@RESULT ".count).data(using: .utf8),
              let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let detail = result.output.split(separator: "\n").suffix(3).joined(separator: " ")
            return .failure(.failed("Couldn't reach \(alias) over SSH. \(detail)".trimmingCharacters(in: .whitespaces)))
        }
        if let conflict = response["conflict"] as? [String: Any],
           let pid = conflict["pid"] as? Int, let port = conflict["port"] as? Int {
            return .failure(.portInUse(PortConflict(
                machine: .remote(alias),
                stem: (conflict["stem"] as? String) ?? "",
                port: port,
                pid: Int32(pid),
                command: (conflict["command"] as? String) ?? ""
            )))
        }
        if let error = response["error"] as? String {
            return .failure(.failed(error))
        }
        return .success(response)
    }

    private static func pythonString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }

    // MARK: - Decoding

    static func machine(alias: String, from response: [String: Any]) -> (RemoteMachine, [Host]) {
        var machine = RemoteMachine(alias: alias, reachable: true)
        machine.home = (response["home"] as? String) ?? "~"
        machine.osName = (response["os_name"] as? String) ?? ""
        machine.isMac = (response["platform"] as? String) == "darwin"
        machine.startsAt = (response["starts_at"] as? String) ?? "login"
        machine.repositories = (response["repos"] as? [String]) ?? []
        if let problem = response["service_problem"] as? String {
            machine.error = problem
        } else if let tools = response["tools"] as? [String: Any], ((tools["main_js"] as? String) ?? "").isEmpty {
            machine.error = "even-terminal isn't on \(alias)'s login-shell PATH."
        }
        for entry in response["hosts"] as? [[String: Any]] ?? [] {
            if let stem = entry["stem"] as? String, let command = entry["log_command"] as? String {
                machine.logCommands[stem] = command
            }
        }
        let profiles = (response["profiles"] as? [[String: Any]] ?? []).map {
            ClaudeProfile(label: ($0["label"] as? String) ?? "?", configDirectory: $0["dir"] as? String)
        }
        if !profiles.isEmpty {
            machine.profiles = profiles
        }
        let hosts = (response["hosts"] as? [[String: Any]] ?? []).compactMap { entry -> Host? in
            guard let stem = entry["stem"] as? String,
                  let path = entry["path"] as? String,
                  let settings = entry["settings"] as? [String: Any] else { return nil }
            return Host(
                machine: .remote(alias),
                stem: stem,
                configPath: path,
                settings: settings,
                profileDirectory: entry["profile_dir"] as? String,
                sessionFilter: (entry["session_filter"] as? Bool) ?? false,
                status: status(from: entry["status"] as? [String: Any] ?? [:])
            )
        }
        return (machine, hosts)
    }

    private static func status(from fields: [String: Any]) -> AgentStatus {
        guard (fields["unit"] as? Bool) == true else { return .notInstalled }
        let active = (fields["active"] as? String) ?? ""
        let pid = (fields["pid"] as? Int) ?? 0
        let enabled = (fields["enabled"] as? String) ?? ""
        let lastExit = (fields["exit"] as? String).flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
        if active == "active", pid > 0 { return .running(pid: Int32(pid)) }
        if ["activating", "reloading", "deactivating"].contains(active) || (active == "failed" && enabled == "enabled") {
            return .waiting(lastExit: lastExit)
        }
        return .stopped
    }
}
