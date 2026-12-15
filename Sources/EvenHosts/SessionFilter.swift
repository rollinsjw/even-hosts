import Foundation

/// Optional add-on that makes a host list only its project folder's sessions.
///
/// Even Terminal asks the Claude Agent SDK for `listSessions({ limit })`, which returns every
/// session in the account's config folder, across all projects. The Even App never passes a
/// folder. These two ES modules are loaded into Even Terminal with `node --import` and wrap the
/// SDK's `listSessions` so a missing `dir` defaults to `EVEN_HOSTS_SESSION_FOLDER`. The SDK then
/// returns that folder's sessions, including its git worktrees. Nothing else in Even Terminal changes.
enum SessionFilter {
    static let folderVariable = "EVEN_HOSTS_SESSION_FOLDER"
    static let entryFile = "session-filter.mjs"

    static let files: [String: String] = [
        entryFile: #"""
        // Installed by Even Hosts. Loaded with `node --import` before Even Terminal starts.
        import { register } from "node:module";

        register("./session-filter-hooks.mjs", import.meta.url);
        // Keep child processes (Claude Code, MCP servers) from loading this file too.
        delete process.env.NODE_OPTIONS;

        """#,
        "session-filter-hooks.mjs": #"""
        // Installed by Even Hosts. Wraps the Claude Agent SDK so listSessions() without a `dir`
        // lists only the folder in EVEN_HOSTS_SESSION_FOLDER.
        const SDK = "@anthropic-ai/claude-agent-sdk";
        const PREFIX = "even-hosts-sdk:";

        export async function resolve(specifier, context, nextResolve) {
          if (specifier === SDK) {
            const real = await nextResolve(specifier, context);
            return { url: PREFIX + encodeURIComponent(real.url), format: "module", shortCircuit: true };
          }
          return nextResolve(specifier, context);
        }

        export async function load(url, context, nextLoad) {
          if (!url.startsWith(PREFIX)) {
            return nextLoad(url, context);
          }
          const real = JSON.stringify(decodeURIComponent(url.slice(PREFIX.length)));
          const source = `
        import * as sdk from ${real};
        export * from ${real};
        export async function listSessions(options = {}) {
          const folder = process.env.EVEN_HOSTS_SESSION_FOLDER;
          return sdk.listSessions(folder && !options.dir ? { ...options, dir: folder } : options);
        }
        `;
          return { format: "module", source, shortCircuit: true };
        }

        """#,
    ]

    static func directory(evenTerminalDirectory: String) -> String {
        evenTerminalDirectory + "/even-hosts"
    }

    static func nodeOptions(evenTerminalDirectory: String) -> String {
        let path = directory(evenTerminalDirectory: evenTerminalDirectory) + "/" + entryFile
        return path.contains(" ") ? "--import=\"\(path)\"" : "--import=\(path)"
    }

    /// Writes the modules into ~/.even-terminal/even-hosts on this Mac.
    static func installLocally() throws {
        let folder = directory(evenTerminalDirectory: Paths.evenTerminalDirectory)
        try FileManager.default.createDirectory(
            atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (name, contents) in files {
            try contents.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8)
        }
    }
}
