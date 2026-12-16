import AppKit
import SwiftUI

@main
struct EvenHostsApp: App {
    @StateObject private var store = HostStore()

    init() {
        CommandLineMode.runIfRequested()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(store: store)
        } label: {
            Image(systemName: "eyeglasses")
        }

        WindowGroup("Even Host", id: "edit", for: String.self) { $value in
            HostFormView(store: store, reference: HostReference(value ?? "local/"))
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        WindowGroup("Pair with Even App", id: "qr", for: String.self) { $value in
            PairingView(store: store, reference: HostReference(value ?? "local/"))
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

struct MenuContent: View {
    @ObservedObject var store: HostStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let error = store.toolchainError {
            Text(error)
        } else if store.toolchain == nil {
            Text("Looking for even-terminal…")
        }

        Section("This Mac") {
            hostList(store.hosts(on: .local))
        }

        ForEach(store.remotes) { remote in
            Section(remote.osName.isEmpty ? remote.alias : "\(remote.alias) · \(remote.osName)") {
                if remote.reachable == nil {
                    Text("Connecting…")
                } else if remote.reachable == false {
                    Text("Unreachable: \(remote.error ?? "unknown error")")
                } else {
                    if let error = remote.error {
                        Text(error)
                    }
                    if !remote.startsAtBoot {
                        Text(remote.isMac
                            ? "Hosts start when you log in on that Mac"
                            : "Lingering is off: hosts start only after you log in there")
                    }
                    hostList(store.hosts(on: .remote(remote.alias)))
                }
            }
        }

        Divider()
        Button("New Host…") { show("edit", HostReference(machine: .local, stem: "")) }
            .keyboardShortcut("n")
        Menu("Remote Machines") {
            ForEach(store.remotes) { remote in
                Button("New Host on \(remote.alias)…") { show("edit", HostReference(machine: .remote(remote.alias), stem: "")) }
                    .disabled(remote.reachable != true)
            }
            if !store.remotes.isEmpty {
                Divider()
            }
            Button("Add SSH Host…", action: addRemote)
            ForEach(store.remotes) { remote in
                Button("Stop Managing \(remote.alias)") { store.forgetRemote(remote.alias) }
            }
        }
        Toggle("Open Even Hosts at Login", isOn: Binding(
            get: { store.opensAtLogin },
            set: { store.setOpensAtLogin($0) }
        ))
        Button("Refresh") { store.refresh(includeRemotes: true) }
            .keyboardShortcut("r")
        Divider()
        Button("Quit Even Hosts") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    @ViewBuilder
    private func hostList(_ hosts: [Host]) -> some View {
        if hosts.isEmpty {
            Text("No hosts yet")
        }
        ForEach(hosts) { host in
            Menu("\(host.status.symbol)  \(host.name) — \((host.projectDirectory as NSString).lastPathComponent)") {
                hostMenu(host)
            }
        }
    }

    @ViewBuilder
    private func hostMenu(_ host: Host) -> some View {
        Text(host.status.summary)
        Text("Folder: \(Paths.abbreviate(host.projectDirectory))")
        Text("Claude: \(store.profileLabel(host.profileDirectory, on: host.machine))")
        Text("Approvals: \(host.approval.title)")
        Text(host.sessionFilter ? "Sessions: this folder only" : "Sessions: every folder")
        Text(host.useInstalledClaude ? "Claude Code: installed" : "Claude Code: bundled with Even Terminal")
        Text("Port \(host.port) · \(host.networkMode)")
        Divider()
        Button("Show Pairing QR Code") { show("qr", host.reference) }
        Button(host.status == .notInstalled ? "Set Up as Login Service…" : "Edit…") { show("edit", host.reference) }
        switch host.status {
        case .running, .waiting:
            Button("Restart") { Task { report(await store.restart(host)) } }
            Button("Stop") { Task { await store.stop(host) } }
        case .stopped:
            Button("Start") { Task { report(await store.start(host)) } }
        case .notInstalled:
            EmptyView()
        }
        Divider()
        switch host.machine {
        case .local:
            Button("Open Project Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: host.projectDirectory)) }
            Button("Open Log") { openLog(host) }
        case .remote(let alias):
            Button("Open Shell in Project Folder") {
                TerminalLauncher.ssh(alias, "cd \(TerminalLauncher.quote(host.projectDirectory)) && exec \"$SHELL\" -l")
            }
            if host.status != .notInstalled {
                if let command = store.remote(alias)?.logCommands[host.stem] {
                    Button("Follow Log") { TerminalLauncher.ssh(alias, command) }
                }
            }
        }
        if host.status != .notInstalled {
            Divider()
            Button("Remove Login Service…") { confirmRemove(host) }
        }
    }

    private func show(_ id: String, _ reference: HostReference) {
        openWindow(id: id, value: reference.value)
        NSApp.activate()
    }

    private func openLog(_ host: Host) {
        let path = FileManager.default.fileExists(atPath: host.launchdLogPath)
            ? host.launchdLogPath
            : (host.settings["logDir"] as? String) ?? Paths.evenTerminalDirectory + "/logs"
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    private func addRemote() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Add an SSH host"
        alert.informativeText = "Use a Host name from your ~/.ssh/config. It needs key-based SSH (no password prompt), python3, systemd and even-terminal on its bash PATH."
        let field = NSComboBox(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        let known = SSHConfig.hostAliases().filter { alias in !store.remotes.contains { $0.alias == alias } }
        field.addItems(withObjectValues: known)
        field.completes = true
        if let first = known.first {
            field.stringValue = first
        }
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            store.addRemote(field.stringValue)
        }
    }

    private func report(_ result: Result<Void, HostError>) {
        guard case .failure(let error) = result else { return }
        NSApp.activate()
        let alert = NSAlert()
        guard case .portInUse(let conflict) = error else {
            alert.messageText = "Couldn't start the host"
            alert.informativeText = error.description
            alert.runModal()
            return
        }
        alert.messageText = "Port \(conflict.port) is in use on \(conflict.machine.title)"
        alert.informativeText = "PID \(conflict.pid): \(conflict.command)"
            + (conflict.isEvenTerminal ? "\n\nThis looks like an Even Terminal server started by hand." : "")
        if conflict.isEvenTerminal {
            alert.addButton(withTitle: "Stop It and Start")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                Task { report(await store.stopConflictAndStart(conflict)) }
            }
        } else {
            alert.runModal()
        }
    }

    private func confirmRemove(_ host: Host) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Remove \(host.name)'s login service on \(host.machine.title)?"
        alert.informativeText = "The server stops and won't start at login. Keeping the config lets you set it up again with the same pairing. Removing the config too unpairs the phone."
        alert.addButton(withTitle: "Remove Service")
        alert.addButton(withTitle: "Remove Service and Config")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: Task { await store.removeService(host, trashConfig: false) }
        case .alertSecondButtonReturn: Task { await store.removeService(host, trashConfig: true) }
        default: break
        }
    }
}

enum TerminalLauncher {
    /// Opens Terminal with an interactive SSH session running `command` on `alias`.
    static func ssh(_ alias: String, _ command: String) {
        let script = "#!/bin/zsh\nexec ssh -t \(quote(alias)) \(quote(command))\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("even-hosts-\(UUID().uuidString).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch {
            NSSound.beep()
        }
    }

    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
