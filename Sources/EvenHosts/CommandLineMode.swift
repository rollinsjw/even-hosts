import Foundation

/// A small headless interface to the same code the menu uses, for scripting and checks:
///   EvenHosts --list
///   EvenHosts --create <name> <project folder> <port> [claude config dir]
///   EvenHosts --remove <name>
enum CommandLineMode {
    static func runIfRequested() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first, command.hasPrefix("--"), command != "--open" else { return }
        exit(run(command, Array(arguments.dropFirst())))
    }

    private static func run(_ command: String, _ arguments: [String]) -> Int32 {
        switch command {
        case "--list":
            for host in HostStore.loadHosts() {
                let profile = host.profileDirectory.map(Paths.abbreviate) ?? "default"
                print("\(host.stem)\tname=\(host.name)\tport=\(host.port)\tcwd=\(Paths.abbreviate(host.projectDirectory))\tclaude=\(profile)\t\(host.status.summary)")
            }
            return 0
        case "--create":
            guard arguments.count >= 3, let port = Int(arguments[2]) else {
                print("usage: --create <name> <project folder> <port> [claude config dir]")
                return 2
            }
            let toolchain: Toolchain
            switch Toolchain.discover() {
            case .success(let found): toolchain = found
            case .failure(let error):
                print(error.description)
                return 1
            }
            let draft = HostDraft(
                name: arguments[0],
                projectDirectory: Paths.expandTilde(arguments[1]),
                profileDirectory: arguments.count > 3 ? Paths.expandTilde(arguments[3]) : nil,
                port: port,
                networkMode: "tailscale"
            )
            let others = HostStore.loadHosts().filter { $0.stem != draft.name }
            switch HostStore.write(draft, existing: nil, others: others, toolchain: toolchain) {
            case .success(let stem):
                print("created \(stem)")
                return 0
            case .failure(let error):
                print(error.description)
                return 1
            }
        case "--pairing-link":
            guard let stem = arguments.first, let host = HostStore.loadHosts().first(where: { $0.stem == stem }) else {
                print("usage: --pairing-link <name>")
                return 2
            }
            let tailscale = (try? Toolchain.discover().get())?.tailscale
            switch Pairing.link(for: host, tailscale: tailscale) {
            case .success(let url):
                print(url.absoluteString)
                return 0
            case .failure(let error):
                print(error.description)
                return 1
            }
        case "--remove":
            guard let stem = arguments.first else { return 2 }
            LaunchAgent.remove(LaunchAgent.label(for: stem))
            print("removed login service for \(stem)")
            return 0
        case "--profiles":
            for profile in ProfileCatalog.load() {
                print("\(profile.label)\t\(profile.configDirectory.map(Paths.abbreviate) ?? "~/.claude")")
            }
            return 0
        case "--remote-list":
            guard let alias = arguments.first else { return 2 }
            switch RemoteAgent.call(alias, "probe", timeout: 60) {
            case .success(let response):
                let (machine, hosts) = RemoteAgent.machine(alias: alias, from: response)
                print("home=\(machine.home) os=\(machine.osName) startsAt=\(machine.startsAt) repos=\(machine.repositories.count) \(machine.error ?? "")")
                for profile in machine.profiles {
                    print("profile\t\(profile.label)\t\(profile.configDirectory ?? "default")")
                }
                for host in hosts {
                    print("\(host.stem)\tname=\(host.name)\tport=\(host.port)\tcwd=\(host.projectDirectory)\tclaude=\(host.profileDirectory ?? "default")\tapprovals=\(host.approval.rawValue)\tcli=\(host.useInstalledClaude ? "installed" : "bundled")\t\(host.status.summary)")
                }
                return 0
            case .failure(let error):
                print(error.description)
                return 1
            }
        case "--remote-create":
            guard arguments.count >= 4, let port = Int(arguments[3]) else {
                print("usage: --remote-create <alias> <name> <project folder> <port> [claude config dir]")
                return 2
            }
            let alias = arguments[0]
            guard case .success(let response) = RemoteAgent.call(alias, "probe", timeout: 60) else {
                print("couldn't reach \(alias)")
                return 1
            }
            let (machine, hosts) = RemoteAgent.machine(alias: alias, from: response)
            let draft = HostDraft(
                name: arguments[1],
                projectDirectory: arguments[2],
                profileDirectory: arguments.count > 4 ? arguments[4] : nil,
                port: port,
                networkMode: "tailscale"
            )
            switch HostStore.writeRemote(draft, alias: alias, home: machine.home, existing: nil, others: hosts) {
            case .success(let stem):
                print("created \(stem) on \(alias)")
                return 0
            case .failure(let error):
                print(error.description)
                return 1
            }
        case "--remote":
            // --remote <alias> <command> <stem>: start, stop, restart, remove, pairing
            guard arguments.count >= 3 else { return 2 }
            switch RemoteAgent.call(arguments[0], arguments[1], ["stem": arguments[2]]) {
            case .success(let response):
                print((response["url"] as? String) ?? "ok")
                return 0
            case .failure(let error):
                print(error.description)
                return 1
            }
        default:
            print("unknown option \(command)")
            return 2
        }
    }
}
