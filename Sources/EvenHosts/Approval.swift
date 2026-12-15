import Foundation

/// What Claude may do from the glasses without asking. Even Terminal auto-approves only the
/// tools in its config's `claude.allowedTools` (read/search tools by default) and sends a
/// permission prompt to the phone for everything else.
enum ApprovalLevel: String, CaseIterable, Identifiable {
    case readOnly
    case edits
    case everything
    /// A hand-edited list; left untouched.
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readOnly: return "Ask before edits and commands"
        case .edits: return "Auto-approve file edits"
        case .everything: return "Auto-approve edits and shell commands"
        case .custom: return "Custom list (keep as is)"
        }
    }

    /// Even Terminal 0.20.1's built-in list (`sdkOptions` in its dist/main.js).
    static let readTools = [
        "Read", "Glob", "Grep", "ToolSearch", "WebSearch", "WebFetch", "TaskOutput",
        "ExitPlanMode", "ListMcpResources", "ReadMcpResource", "TodoWrite", "TaskUpdate",
    ]
    static let editTools = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    static let commandTools = ["Bash", "BashOutput", "KillShell", "Task", "Agent", "Skill"]

    /// `nil` means "use Even Terminal's default list" (the key is removed).
    var allowedTools: [String]? {
        switch self {
        case .readOnly, .custom: return nil
        case .edits: return Self.readTools + Self.editTools
        case .everything: return Self.readTools + Self.editTools + Self.commandTools
        }
    }

    static func detect(_ settings: [String: Any]) -> ApprovalLevel {
        guard let list = (settings["claude"] as? [String: Any])?["allowedTools"] as? [String] else {
            return .readOnly
        }
        let tools = Set(list)
        for level in [ApprovalLevel.edits, .everything] where tools == Set(level.allowedTools ?? []) {
            return level
        }
        return .custom
    }

    func apply(to settings: inout [String: Any]) {
        guard self != .custom else { return }
        var claude = (settings["claude"] as? [String: Any]) ?? [:]
        claude["allowedTools"] = allowedTools
        settings["claude"] = claude.isEmpty ? nil : claude
    }
}
