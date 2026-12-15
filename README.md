# Even Hosts

A macOS menu bar app for running several [Even Terminal](https://www.npmjs.com/package/@evenrealities/even-terminal) hosts, one per Claude account and project. Each host can run on this Mac or on an SSH machine, starts by itself after a restart, and shows a pairing QR code for the Even App.

Even Hosts isn't affiliated with Even Realities.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/rollinsjw/even-hosts/main/install.sh | zsh
```

The script builds from source, installs `~/Applications/Even Hosts.app` and opens it. Run it again to update. To remove the app, run it with `--uninstall` (`… | zsh -s -- --uninstall`).

You need:
- macOS 15 or later
- the Xcode Command Line Tools (`xcode-select --install`), for the Swift compiler
- Even Terminal: `npm install -g @evenrealities/even-terminal`
- Claude Code, and Tailscale if your phone isn't on the same Wi-Fi

## How it works

- Each host is an Even Terminal config in `~/.even-terminal/<name>.json`. The default `config.json` shows up too.
- Each host runs as a LaunchAgent (`~/Library/LaunchAgents/io.github.rollinsjw.even-hosts.host.<name>.plist`). It starts at login and launchd restarts it if it quits.
- The Claude account is set with `CLAUDE_CONFIG_DIR` in the LaunchAgent's environment. Accounts are found from `alias x="CLAUDE_CONFIG_DIR=… claude"` lines in your shell files and from `~/.claude-*` folders.
- The QR code is built from the host's token file and address, using the same link Even Terminal prints at startup.

## Approvals

Even Terminal auto-approves only the tools in a config's `claude.allowedTools`. By default that's read and search tools, so every edit asks on the phone. Each host's **Approvals** setting writes that list:

- **Ask before edits and commands**: Even Terminal's default.
- **Auto-approve file edits**: adds Edit, Write, MultiEdit and NotebookEdit. This is the default for new hosts.
- **Auto-approve edits and shell commands**: also adds Bash, subagents and skills.

## Remote machines

**Remote Machines › Add SSH Host…** takes a `Host` name from `~/.ssh/config`. The app runs a Python helper over `ssh <host> python3 -` and never installs anything there.

The remote machine needs:
- key-based SSH (no password prompt)
- python3
- even-terminal on the login shell's PATH (nvm is fine)

| Remote OS | Service | Starts |
| --- | --- | --- |
| Ubuntu, Fedora, other systemd distros | `~/.config/systemd/user/even-hosts-<name>.service` | at boot if lingering is on (`loginctl enable-linger`), otherwise at login |
| macOS | `~/Library/LaunchAgents/io.github.rollinsjw.even-hosts.host.<name>.plist` | when you log in on that Mac |

Remote hosts get the same menu as local ones. The project folder is a text field with a **Repos** list of git repos found in the remote home folder. **Follow Log** and **Open Shell in Project Folder** open Terminal over SSH.

## Build

```sh
./build.sh --open   # builds, installs to ~/Applications/Even Hosts.app, opens it
```

Run it again after changing the code. It quits the running copy first. Turn on "Open Even Hosts at Login" from the menu to keep the menu around after a restart. The hosts start at login either way.

## Menu

- **New Host…**: name, project folder, Claude account, port, and phone connection (Tailscale or Wi-Fi). Saving writes the config and LaunchAgent, starts the host, and shows its QR code.
- **Per host**: show the QR code, edit, restart, stop or start, open the folder or log, remove the login service.
  - **Stop** keeps the host stopped across logins until you start it again.
  - **Set Up as Login Service…** appears for configs you made by hand. It reuses the config and token, so the phone stays paired.
  - If the port is held by an `even-terminal` you started in Terminal, it offers to stop that process.

## Command line

```sh
EVEN="$HOME/Applications/Even Hosts.app/Contents/MacOS/EvenHosts"
"$EVEN" --list
"$EVEN" --create <name> <project folder> <port> [claude config dir]
"$EVEN" --pairing-link <name>
"$EVEN" --remove <name>     # removes the login service, keeps the config
"$EVEN" --remote-list <ssh host>
"$EVEN" --remote-create <ssh host> <name> <project folder> <port> [claude config dir]
"$EVEN" --remote <ssh host> start|stop|restart|remove|pairing <name>
```

Logs from launchd go to `~/.even-terminal/logs-launchd/<name>.log`. That log includes the pairing token, so the folder is private (0700).
