import AppKit
import SwiftUI

struct HostFormView: View {
    @ObservedObject var store: HostStore
    let reference: HostReference

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var machine: Machine = .local
    @State private var draft = HostDraft()
    @State private var loaded = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var conflict: PortConflict?

    private var isNew: Bool { reference.stem.isEmpty }
    private var existing: Host? { isNew ? nil : store.host(reference) }
    private var remote: RemoteMachine? {
        if case .remote(let alias) = machine { return store.remote(alias) }
        return nil
    }

    var body: some View {
        Form {
            Section {
                if isNew {
                    Picker("Machine", selection: $machine) {
                        ForEach(store.machines, id: \.self) { candidate in
                            Text(candidate.title).tag(candidate)
                        }
                    }
                    .onChange(of: machine) { _, newMachine in
                        draft.port = store.nextFreePort(on: newMachine)
                        draft.profileDirectory = nil
                        draft.projectDirectory = ""
                    }
                } else {
                    LabeledContent("Machine", value: machine.title)
                }
                TextField("Name", text: $draft.name, prompt: Text("personal"))
                    .disabled(!isNew)
                folderField
                Picker("Claude account", selection: $draft.profileDirectory) {
                    ForEach(store.profiles(on: machine)) { profile in
                        Text(profile.label).tag(profile.configDirectory)
                    }
                }
                Picker("Approvals", selection: $draft.approval) {
                    ForEach(ApprovalLevel.allCases.filter { $0 != .custom || draft.approval == .custom }) { level in
                        Text(level.title).tag(level)
                    }
                }
                Toggle(isOn: $draft.useInstalledClaude) {
                    Text("Use installed Claude Code")
                    Text("Without this, Even Terminal runs its own bundled copy, which only updates with Even Terminal.")
                }
                Toggle(isOn: $draft.sessionFilter) {
                    Text("Only list this folder's sessions")
                    Text("Without this, the glasses list every session for this Claude account, from every folder.")
                }
            }
            Section {
                TextField("Port", value: $draft.port, format: .number.grouping(.never))
                Picker("Phone connection", selection: $draft.networkMode) {
                    Text("Tailscale").tag("tailscale")
                    Text("Local network (same Wi-Fi)").tag("lan")
                    if !["tailscale", "lan"].contains(draft.networkMode) {
                        Text(draft.networkMode).tag(draft.networkMode)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                    Text(footerText).foregroundStyle(.secondary)
                    if draft.approval == .everything {
                        Text("Claude will run shell commands from the glasses without asking.")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(saveTitle, action: save)
                    .disabled(saving || !canSave)
            }
        }
        .navigationTitle(isNew ? "New Even Host" : "Edit \(existing?.name ?? reference.stem)")
        .onAppear(perform: load)
        .alert(
            "Port \(conflict?.port ?? 0) is in use",
            isPresented: Binding(get: { conflict != nil }, set: { if !$0 { conflict = nil } }),
            presenting: conflict
        ) { conflict in
            if conflict.isEvenTerminal {
                Button("Stop It and Start") { stopConflict(conflict) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { conflict in
            Text("PID \(conflict.pid): \(conflict.command)"
                + (conflict.isEvenTerminal ? "\n\nThis looks like an Even Terminal server started by hand. The settings are saved; stop it to hand the port to the login service." : ""))
        }
    }

    @ViewBuilder
    private var folderField: some View {
        switch machine {
        case .local:
            LabeledContent("Project folder") {
                HStack {
                    Text(draft.projectDirectory.isEmpty ? "None" : Paths.abbreviate(draft.projectDirectory))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(draft.projectDirectory.isEmpty ? .secondary : .primary)
                    Button("Choose…", action: chooseFolder)
                }
            }
        case .remote:
            LabeledContent("Project folder") {
                HStack {
                    TextField("Project folder", text: $draft.projectDirectory, prompt: Text("/home/…/repo"))
                        .labelsHidden()
                    Menu("Repos") {
                        ForEach(remote?.repositories ?? [], id: \.self) { path in
                            Button(path.replacingOccurrences(of: remote?.home ?? "\u{0}", with: "~")) {
                                draft.projectDirectory = path
                            }
                        }
                    }
                    .fixedSize()
                    .disabled((remote?.repositories ?? []).isEmpty)
                }
            }
        }
    }

    private var footerText: String {
        switch machine {
        case .local:
            return "Runs as a login service on this Mac: it starts now, at every login, and restarts if it quits."
        case .remote(let alias):
            let service = remote?.isMac == true ? "a LaunchAgent" : "a systemd user service"
            let when: String
            if remote?.startsAtBoot ?? true {
                when = "at every boot"
            } else if remote?.isMac == true {
                when = "whenever you log in on that Mac"
            } else {
                when = "whenever you log in there (run loginctl enable-linger there to start at boot)"
            }
            return "Runs as \(service) on \(alias): it starts now, \(when), and restarts if it quits."
        }
    }

    private var canSave: Bool {
        switch machine {
        case .local: return store.toolchain != nil
        case .remote(let alias): return store.remote(alias)?.reachable == true
        }
    }

    private var saveTitle: String {
        if saving { return "Saving…" }
        if isNew { return "Create and Start" }
        return existing?.status == .notInstalled ? "Set Up and Start" : "Save and Restart"
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        machine = reference.machine
        if let host = existing {
            draft.name = host.name
            draft.projectDirectory = host.projectDirectory
            draft.profileDirectory = host.profileDirectory ?? guessProfile(for: host)
            draft.port = host.port
            draft.networkMode = host.networkMode
            // A host that isn't a service yet still has Even Terminal's ask-for-everything default.
            draft.approval = host.status == .notInstalled && host.approval == .readOnly ? .edits : host.approval
            draft.sessionFilter = host.status == .notInstalled || host.sessionFilter
            draft.useInstalledClaude = host.status == .notInstalled || host.useInstalledClaude
        } else {
            draft.port = store.nextFreePort(on: machine)
        }
    }

    /// For a host that isn't a login service yet, preselect the alias whose name ends with the
    /// host's name (e.g. host "personal" → alias claude-personal).
    private func guessProfile(for host: Host) -> String? {
        guard host.status == .notInstalled else { return nil }
        return store.profiles(on: host.machine).first {
            $0.configDirectory != nil && $0.label.contains("-" + host.name)
        }?.configDirectory
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the project (git repo) new sessions should start in."
        if !draft.projectDirectory.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: draft.projectDirectory)
        }
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url {
            draft.projectDirectory = url.path
        }
    }

    private func save() {
        saving = true
        errorMessage = nil
        let draft = self.draft
        let machine = self.machine
        Task {
            let result = await store.save(draft, on: machine, existingStem: isNew ? nil : reference.stem)
            saving = false
            switch result {
            case .success(let savedStem):
                finish(HostReference(machine: machine, stem: savedStem))
            case .failure(.portInUse(let conflict)):
                self.conflict = conflict
            case .failure(let error):
                errorMessage = error.description
            }
        }
    }

    private func stopConflict(_ conflict: PortConflict) {
        saving = true
        Task {
            let result = await store.stopConflictAndStart(conflict)
            saving = false
            switch result {
            case .success: finish(HostReference(machine: conflict.machine, stem: conflict.stem))
            case .failure(let error): errorMessage = error.description
            }
        }
    }

    private func finish(_ saved: HostReference) {
        if isNew {
            openWindow(id: "qr", value: saved.value)
        }
        dismiss()
    }
}

struct PairingView: View {
    @ObservedObject var store: HostStore
    let reference: HostReference

    @State private var link: URL?
    @State private var message: String?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            Text(store.host(reference)?.name ?? reference.stem)
                .font(.title2.bold())
            Text(reference.machine.title)
                .foregroundStyle(.secondary)
            if let link, let image = Pairing.qrImage(for: link.absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 260, height: 260)
                    .padding(14)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
                Text(verbatim: "\(link.host ?? ""):\(link.port ?? 0)")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                Text("Scan this in the Even App to pair this host.")
                    .font(.callout)
                HStack {
                    Button(copied ? "Copied" : "Copy Pairing Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        copied = true
                    }
                    Button("Refresh") { Task { await load(attempts: 1) } }
                }
            } else if let message {
                Text(message)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
                Button("Try Again") { Task { await load(attempts: 1) } }
            } else {
                ProgressView().frame(width: 288, height: 288)
            }
        }
        .padding(24)
        .frame(minWidth: 340)
        .task { await load(attempts: 15) }
    }

    /// Retries for a few seconds because a just-created host writes its token on first start.
    private func load(attempts: Int) async {
        for attempt in 1...attempts {
            switch await store.pairingLink(reference) {
            case .success(let url):
                link = url
                message = nil
                return
            case .failure(let error):
                if attempt == attempts {
                    link = nil
                    message = error.description
                }
            }
            try? await Task.sleep(for: .seconds(attempt < 3 ? 1 : 2))
        }
    }
}
