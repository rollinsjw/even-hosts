# Even Hosts

A menu bar app for running [Even Terminal](https://www.npmjs.com/package/@evenrealities/even-terminal), the bridge between the Even App on your phone and Claude Code on your computer.

Even Terminal runs one server per terminal window, and it stops when you close the window or restart. I wanted a few of them (one per Claude account or project) that came back by themselves after a reboot, so I wrote this. It also runs them on other machines over SSH.

Not affiliated with Even Realities.

## Install

You need macOS 15 or later, plus Even Terminal:

```sh
npm install -g @evenrealities/even-terminal
```

Then install the app:

```sh
curl -fsSL https://raw.githubusercontent.com/rollinsjw/even-hosts/main/install.sh | zsh
```

It builds the app from source, so the first run may ask you to install Apple's Command Line Tools. Click Install, wait for it to finish, and run the command again. You'll then see a glasses icon in the menu bar.

Run the same command again whenever you want to update.

## Set up your first host

A "host" is one Even Terminal server. Each host has a project folder, a Claude account and its own pairing.

1. Click the glasses icon and choose **New Host…**
2. Give it a short name, like `work` or `personal`.
3. Click **Choose…** and pick the repo you want Claude to work in.
4. Pick a **Claude account** (more on this below).
5. Leave the port as it is unless you know you need another one.
6. For **Phone connection**, choose Tailscale if you use it, or "Local network" if your phone is on the same Wi-Fi.
7. Click **Create and Start**.

A QR code opens. In the Even App, add a host and scan it, and you're done. New sessions from your glasses start in that folder.

The host keeps running after you close the window, and starts again every time you log in. You can quit the menu bar app and the hosts keep going.

## Everyday use

Each host has its own submenu:

- **Show Pairing QR Code**: pair another phone, or pair again after a reset.
- **Edit…**: change the folder, account, approvals, port or connection. Saving restarts the host.
- **Restart / Stop / Start**: a stopped host stays stopped, even after a restart, until you start it again.
- **Open Log**: what to read when something isn't working.
- **Remove Login Service…**: stop it for good. You can keep the config (so the phone stays paired if you set it up again) or remove that too.

● means running. ◐ means it keeps trying to start; that's normal for a few seconds after login while Tailscale connects. ○ means stopped.

Turn on **Open Even Hosts at Login** if you want the menu icon back after a restart. The hosts start either way.

## More than one Claude account

If you use separate Claude Code accounts with aliases like this in `~/.zshrc`:

```sh
alias claude-personal="CLAUDE_CONFIG_DIR=~/.claude-personal claude"
```

the app finds them and lists them by alias name in **Claude account**. Make one host per account, like `work` on the default `~/.claude` and `personal` on `claude-personal`. Each one shows up in the Even App as its own host, with its own sessions and history.

## Which Claude Code a host runs

Out of the box, Even Terminal runs its own copy of Claude Code bundled with it, not the `claude` you install and update. That copy only changes when Even Terminal does, so the Even App can say Claude Code is out of date even right after you update it. New hosts turn on **Use installed Claude Code**, which runs the `claude` on that machine's PATH instead (Even Terminal's `claude.useSystemCli` setting). For an older host, open **Edit…**, turn it on and save.

## Which sessions a host lists

Even Terminal lists every session for the host's Claude account, from every folder, including ones you started in a normal terminal. New hosts turn on **Only list this folder's sessions**, so the glasses show only that project's sessions (and its git worktrees). Turn it off on a host if you want the full list back.

This is done with a small file Even Hosts loads into Even Terminal at startup (in `~/.even-terminal/even-hosts/`). It only changes which sessions are listed; resuming and history work as before.

## Approvals

By default Even Terminal only lets Claude read and search without asking, so every file edit pops up an approval on your phone. Set **Approvals** on each host:

- **Ask before edits and commands**: Even Terminal's default.
- **Auto-approve file edits**: Claude can change files in the project without asking. This is the default for new hosts.
- **Auto-approve edits and shell commands**: Claude can also run any shell command without asking. Only use this on a machine and repo you're happy to let it loose on.

## Hosts on another machine

You can run hosts on a Linux box or another Mac you can SSH into, for example a desktop at home.

The other machine needs:
- SSH with a key (a password prompt won't work)
- `python3`
- Even Terminal installed and on the login shell's `PATH`

Then:

1. Choose **Remote Machines › Add SSH Host…** and pick the name from your `~/.ssh/config`.
2. After a few seconds it appears as its own section in the menu.
3. Choose **Remote Machines › New Host on <name>…**. Instead of a folder picker, type a path or choose one from **Repos**, the git repos it found in your home folder there. The account list comes from that machine's aliases.

Remote hosts have the same submenu. **Follow Log** and **Open Shell in Project Folder** open Terminal with an SSH session.

When they start:
- **Ubuntu, Fedora and other systemd distros**: at boot, if lingering is on for your user (`loginctl enable-linger`). Otherwise when you log in there.
- **macOS**: when you log in on that Mac.

Nothing is installed on the other machine apart from the host's own config and service file.

## Limitations

- **macOS 15 or later only, built from source.** There's no signed, prebuilt download yet, so installing needs Apple's Command Line Tools.
- **Tested on Fedora and macOS.** Ubuntu uses the same systemd setup as Fedora, but I haven't run it on a real Ubuntu machine. Windows and WSL aren't supported.
- **Remote Macs start hosts at login, not at boot.** Someone has to be logged in on that Mac, which is also what gives Claude access to its keychain login.
- **One Claude account per host.** You can't choose an account per session. Make another host for each account.
- **One folder per host.** The Even App starts every new session in the host's project folder, so working on two projects from the glasses means two hosts.
- **The session filter hooks into Even Terminal's internals.** A later Even Terminal could break it. If a filtered host stops listing sessions, turn the filter off on that host. Sessions started in a subfolder of the project aren't listed.
- **Updating Node breaks hosts until you re-save them.** Each host's service records the full path to `node`. After switching Node versions with nvm, open **Edit…** on each host and save.
- **Approvals and accounts only cover sessions started from the glasses.** A terminal attached with `even-terminal claude` uses your shell's Claude account and Claude Code's own permission settings. Put `CLAUDE_CONFIG_DIR=~/.claude-personal` in front to attach on another account.
- **Accounts are found from aliases only.** The app reads aliases that run `claude` with `CLAUDE_CONFIG_DIR=…` (also with `command` or `env`). Shell functions aren't detected, but any `~/.claude-*` folder still shows up in the list. Only the account carries over, not other flags in the alias.
- **Built against Even Terminal 0.20.1.** The QR link format and the default approval list come from that version. A later Even Terminal could change them.
- **Status isn't instant.** Local hosts refresh every 5 seconds and remote machines every 30 seconds. Use **Refresh** to check sooner.
- **Stop Managing doesn't stop anything.** It only hides a remote machine from the menu. Its hosts keep running there.

## If something goes wrong

- **Port is in use**: you probably still have Even Terminal running in a terminal. The app offers to stop it for you.
- **Stuck on ◐**: open the log. "Tailscale IPv4 unavailable" means Tailscale isn't connected on that machine.
- **QR code says there's no token yet**: the host hasn't started once. Start it, then press Try Again.
- **A remote machine shows Unreachable**: check that `ssh <name>` works in Terminal without asking for a password.
- **Phone can't connect**: the phone and the computer need to be on the same Tailscale network or the same Wi-Fi.

## Where things live

| What | Where |
| --- | --- |
| Host settings and pairing tokens | `~/.even-terminal/<name>.json` and `<name>.json.token` (Even Terminal's own files) |
| Login services on a Mac | `~/Library/LaunchAgents/io.github.rollinsjw.even-hosts.host.<name>.plist` |
| Login services on Linux | `~/.config/systemd/user/even-hosts-<name>.service` |
| Session filter | `~/.even-terminal/even-hosts/` |
| Logs on a Mac | `~/.even-terminal/logs-launchd/<name>.log` (these include the pairing token, so keep the folder private) |

You can still run `even-terminal --config ~/.even-terminal/<name>.json …` by hand. The app reads the same files.

## Uninstall

Remove your hosts from the menu first (**Remove Login Service…** on each), then:

```sh
curl -fsSL https://raw.githubusercontent.com/rollinsjw/even-hosts/main/install.sh | zsh -s -- --uninstall
```

## Building it yourself

```sh
git clone https://github.com/rollinsjw/even-hosts.git
cd even-hosts
./build.sh --open
```

The app binary also works from the command line, which is handy for scripting:

```sh
EVEN="$HOME/Applications/Even Hosts.app/Contents/MacOS/EvenHosts"
"$EVEN" --list
"$EVEN" --create <name> <folder> <port> [claude config dir]
"$EVEN" --pairing-link <name>
"$EVEN" --remove <name>
"$EVEN" --remote-list <ssh host>
"$EVEN" --remote-create <ssh host> <name> <folder> <port> [claude config dir]
"$EVEN" --remote <ssh host> start|stop|restart|remove|pairing <name>
```

MIT licensed.
