extension RemoteAgent {
    /// Python 3 helper run on the remote machine. Linux (Ubuntu, Fedora, any systemd distro) uses
    /// systemd user units; macOS uses LaunchAgents. Every command prints one `@@RESULT <json>` line.
    static let script = #"""
import base64, json, os, plistlib, pwd, re, shutil, signal, subprocess, sys, time, urllib.parse

PAYLOAD = json.loads(base64.b64decode(PAYLOAD_B64))
HOME = os.path.expanduser("~")
IS_MAC = sys.platform == "darwin"
ET_DIR = os.path.join(HOME, ".even-terminal")
UNIT_DIR = os.path.join(HOME, ".config", "systemd", "user")
AGENT_DIR = os.path.join(HOME, "Library", "LaunchAgents")
LAUNCHD_LOGS = os.path.join(ET_DIR, "logs-launchd")
LABEL_PREFIX = "io.github.rollinsjw.even-hosts.host."
UID = os.getuid()


def reply(value):
    print("@@RESULT " + json.dumps(value))
    sys.exit(0)


def fail(message):
    reply({"error": message})


def run(args, timeout=20):
    try:
        done = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return done.returncode, (done.stdout or "") + (done.stderr or "")
    except Exception as error:
        return -1, str(error)


def expand(path):
    for prefix in ("${HOME}", "$HOME", "~"):
        if path.startswith(prefix):
            return os.path.normpath(HOME + path[len(prefix):])
    return os.path.normpath(path)


def config_path(stem):
    return os.path.join(ET_DIR, stem + ".json")


def token_path(stem):
    return os.path.join(ET_DIR, "token") if stem == "config" else config_path(stem) + ".token"


def os_name():
    if IS_MAC:
        _, version = run(["sw_vers", "-productVersion"])
        return "macOS " + version.strip()
    try:
        for line in open("/etc/os-release"):
            if line.startswith("PRETTY_NAME="):
                return line.split("=", 1)[1].strip().strip('"')
    except OSError:
        pass
    return "Linux"


def tools():
    shell = pwd.getpwuid(UID).pw_shell or "/bin/bash"
    if shell.endswith("zsh"):
        script = 'for t in even-terminal node claude tailscale; do print -r -- "@@$t=$(whence -p $t)"; done'
    else:
        shell = shutil.which("bash") or "/bin/bash"
        script = 'for t in even-terminal node claude tailscale; do printf "@@%s=%s\\n" "$t" "$(type -P "$t")"; done'
    _, out = run([shell, "-lic", script], timeout=30)
    found = {}
    for line in out.splitlines():
        if line.startswith("@@") and "=" in line:
            key, value = line[2:].split("=", 1)
            found[key] = value.strip()
    even_terminal = found.get("even-terminal", "")
    tailscale = found.get("tailscale", "") or shutil.which("tailscale") or ""
    app_tailscale = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    if not tailscale and IS_MAC and os.access(app_tailscale, os.X_OK):
        tailscale = app_tailscale
    return {
        "even_terminal": even_terminal,
        "main_js": os.path.realpath(even_terminal) if even_terminal else "",
        "node": found.get("node", ""),
        "claude": found.get("claude", ""),
        "tailscale": tailscale,
    }


def profiles():
    alias = re.compile(r"""^\s*alias\s+([A-Za-z0-9_.-]+)=(['"])(.*)\2\s*$""", re.M)
    by_dir = {}
    order = []
    for name in (".bashrc", ".bash_profile", ".bash_aliases", ".profile", ".zshrc", ".zprofile", ".zshenv"):
        try:
            text = open(os.path.join(HOME, name)).read()
        except OSError:
            continue
        for alias_name, _, body in alias.findall(text):
            if not re.search(r"\bclaude\b", body):
                continue
            match = re.search(r"CLAUDE_CONFIG_DIR=([^\s'\"]+)", body)
            if match:
                directory = expand(match.group(1))
            elif "-u CLAUDE_CONFIG_DIR" in body:
                directory = None
            else:
                continue
            if directory not in by_dir:
                by_dir[directory] = []
                order.append(directory)
            if alias_name not in by_dir[directory]:
                by_dir[directory].append(alias_name)
    if None not in by_dir:
        order.insert(0, None)
        by_dir[None] = []
    for entry in sorted(os.listdir(HOME)):
        directory = os.path.join(HOME, entry)
        if entry.startswith(".claude-") and os.path.isdir(directory) and directory not in by_dir and any(
            os.path.exists(os.path.join(directory, marker)) for marker in ("settings.json", "projects")
        ):
            by_dir[directory] = []
            order.append(directory)
    result = []
    for directory in order:
        shown = "~/.claude" if directory is None else directory.replace(HOME, "~", 1)
        names = ", ".join(by_dir[directory])
        result.append({"label": "%s (%s)" % (names, shown) if names else shown, "dir": directory})
    return result


SKIP = {"node_modules", "venv", "__pycache__", "Library", "Applications", "Movies", "Music", "Pictures", "snap"}


def repos():
    found = []

    def walk(directory, depth):
        if len(found) >= 300:
            return
        try:
            entries = os.listdir(directory)
        except OSError:
            return
        if ".git" in entries and directory != HOME:
            found.append(directory)
            return
        if depth == 0:
            return
        for entry in sorted(entries):
            if entry.startswith(".") or entry in SKIP:
                continue
            path = os.path.join(directory, entry)
            if os.path.isdir(path) and not os.path.islink(path):
                walk(path, depth - 1)

    walk(HOME, 3)
    return found


def command_line(pid):
    if IS_MAC:
        return run(["ps", "-o", "command=", "-p", str(pid)])[1].strip()
    try:
        return open("/proc/%d/cmdline" % pid, "rb").read().replace(b"\0", b" ").decode(errors="replace").strip()
    except OSError:
        return ""


def listener(port):
    if IS_MAC:
        _, out = run(["lsof", "-nP", "-iTCP:%d" % port, "-sTCP:LISTEN", "-Fp"])
        match = re.search(r"^p(\d+)", out, re.M)
    else:
        _, out = run(["ss", "-Hltnp", "sport = :%d" % port])
        match = re.search(r"pid=(\d+)", out)
    if not match:
        return None
    pid = int(match.group(1))
    return {"pid": pid, "command": command_line(pid)}


def private_ipv4():
    if IS_MAC:
        _, out = run(["ifconfig"])
        candidates = re.findall(r"inet (\d+\.\d+\.\d+\.\d+)", out)
    else:
        _, out = run(["hostname", "-I"])
        candidates = out.split()
    for address in candidates:
        parts = address.split(".")
        if len(parts) != 4:
            continue
        first, second = int(parts[0]), int(parts[1])
        if first == 10 or (first == 192 and second == 168) or (first == 172 and 16 <= second <= 31):
            return address
    return None


def interface_ipv4(name):
    if IS_MAC:
        _, out = run(["ipconfig", "getifaddr", name])
        return out.strip() or None
    _, out = run(["ip", "-4", "-o", "addr", "show", "dev", name])
    match = re.search(r"inet (\d+\.\d+\.\d+\.\d+)", out)
    return match.group(1) if match else None


def search_path(found):
    directories = []
    for tool in (found["node"], found["claude"], found["tailscale"]):
        if tool and os.path.dirname(tool) not in directories:
            directories.append(os.path.dirname(tool))
    extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    if not IS_MAC:
        extra = ["/usr/local/bin", "/usr/bin", "/bin", "/usr/local/sbin", "/usr/sbin"]
    for directory in extra:
        if directory not in directories:
            directories.append(directory)
    return ":".join(directories)


def write_file(path, data, mode):
    temporary = path + ".tmp"
    with open(temporary, "wb") as handle:
        handle.write(data if isinstance(data, bytes) else data.encode())
    os.chmod(temporary, mode)
    os.replace(temporary, path)


# ---- Service backends: systemd user units (Linux) and LaunchAgents (macOS) ----


class Systemd:
    starts_at = "boot"

    @staticmethod
    def systemctl(*args):
        return run(["systemctl", "--user", *args])

    def unit(self, stem):
        return "even-hosts-%s.service" % stem

    def path(self, stem):
        return os.path.join(UNIT_DIR, self.unit(stem))

    def check(self):
        code, out = self.systemctl("is-system-running")
        if code != 0 and out.strip() in ("", "offline") or "Failed to connect" in out:
            return "systemd user services aren't available for this user."
        return None

    def boot_mode(self):
        _, out = run(["loginctl", "show-user", pwd.getpwuid(UID).pw_name, "-p", "Linger"])
        return "boot" if out.strip() == "Linger=yes" else "login"

    def status(self, stem):
        if not os.path.exists(self.path(stem)):
            return {"unit": False}
        _, out = self.systemctl("show", self.unit(stem), "-p", "ActiveState,SubState,MainPID,UnitFileState,ExecMainStatus")
        props = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
        try:
            pid = int(props.get("MainPID", "0") or 0)
        except ValueError:
            pid = 0
        return {
            "unit": True,
            "active": props.get("ActiveState", ""),
            "pid": pid,
            "enabled": props.get("UnitFileState", ""),
            "exit": props.get("ExecMainStatus", ""),
        }

    def environment(self, stem):
        try:
            text = open(self.path(stem)).read()
        except OSError:
            return {}
        return dict(re.findall(r'^Environment="([A-Za-z_][A-Za-z0-9_]*)=(.*)"$', text, re.M))

    def log_command(self, stem):
        return "journalctl --user -u %s -f -n 100" % self.unit(stem)

    def install(self, stem, name, arguments, environment):
        def quote(value):
            return '"%s"' % value.replace("\\", "\\\\").replace('"', '\\"')
        lines = [
            "[Unit]",
            "Description=Even Terminal host %s (managed by Even Hosts)" % name,
            "After=network-online.target",
            "Wants=network-online.target",
            "",
            "[Service]",
            "ExecStart=" + " ".join(quote(argument) for argument in arguments),
        ]
        lines += ['Environment="%s=%s"' % (key, value.replace("\\", "\\\\").replace('"', '\\"'))
                  for key, value in environment.items()]
        lines += ["Restart=always", "RestartSec=10", "", "[Install]", "WantedBy=default.target", ""]
        os.makedirs(UNIT_DIR, exist_ok=True)
        was_active = self.status(stem).get("active") == "active"
        write_file(self.path(stem), "\n".join(lines), 0o644)
        self.systemctl("daemon-reload")
        if was_active:
            self.systemctl("stop", self.unit(stem))

    def start(self, stem):
        self.systemctl("reset-failed", self.unit(stem))
        code, out = self.systemctl("enable", "--now", self.unit(stem))
        return None if code == 0 else out.strip()

    def stop(self, stem):
        self.systemctl("disable", "--now", self.unit(stem))

    def restart(self, stem):
        code, out = self.systemctl("restart", self.unit(stem))
        return None if code == 0 else out.strip()

    def remove(self, stem):
        self.stop(stem)
        try:
            os.remove(self.path(stem))
        except OSError:
            pass
        self.systemctl("daemon-reload")


class Launchd:
    def __init__(self):
        code, _ = run(["launchctl", "print", "gui/%d" % UID])
        # The gui domain exists only while someone is logged in on the Mac's screen.
        self.domain = "gui/%d" % UID if code == 0 else "user/%d" % UID
        self.starts_at = "login"

    def label(self, stem):
        return LABEL_PREFIX + stem

    def path(self, stem):
        return os.path.join(AGENT_DIR, self.label(stem) + ".plist")

    def check(self):
        return None

    def boot_mode(self):
        return "login"

    def target(self, stem):
        return "%s/%s" % (self.domain, self.label(stem))

    def loaded(self, stem):
        code, out = run(["launchctl", "print", self.target(stem)])
        return out if code == 0 else None

    def status(self, stem):
        if not os.path.exists(self.path(stem)):
            return {"unit": False}
        out = self.loaded(stem)
        if out is None:
            return {"unit": True, "active": "inactive", "pid": 0, "enabled": "disabled", "exit": ""}
        pid = re.search(r"^\s*pid = (\d+)", out, re.M)
        last = re.search(r"^\s*last exit code = (.+)$", out, re.M)
        return {
            "unit": True,
            "active": "active" if pid else "activating",
            "pid": int(pid.group(1)) if pid else 0,
            "enabled": "enabled",
            "exit": last.group(1).strip() if last else "",
        }

    def environment(self, stem):
        try:
            with open(self.path(stem), "rb") as handle:
                return plistlib.load(handle).get("EnvironmentVariables", {})
        except (OSError, ValueError):
            return {}

    def log_command(self, stem):
        return "tail -n 100 -f %s" % os.path.join(LAUNCHD_LOGS, stem + ".log")

    def install(self, stem, name, arguments, environment):
        os.makedirs(AGENT_DIR, exist_ok=True)
        os.makedirs(LAUNCHD_LOGS, mode=0o700, exist_ok=True)
        log = os.path.join(LAUNCHD_LOGS, stem + ".log")
        plist = {
            "Label": self.label(stem),
            "ProgramArguments": arguments,
            "EnvironmentVariables": dict(environment, HOME=HOME),
            "RunAtLoad": True,
            "KeepAlive": True,
            "ThrottleInterval": 15,
            "ProcessType": "Interactive",
            "StandardOutPath": log,
            "StandardErrorPath": log,
        }
        was_loaded = self.loaded(stem) is not None
        write_file(self.path(stem), plistlib.dumps(plist), 0o644)
        if was_loaded:
            self.bootout(stem)

    def bootout(self, stem):
        run(["launchctl", "bootout", self.target(stem)])
        for _ in range(20):
            if self.loaded(stem) is None:
                break
            time.sleep(0.25)

    def start(self, stem):
        run(["launchctl", "enable", self.target(stem)])
        out = ""
        for _ in range(10):
            code, out = run(["launchctl", "bootstrap", self.domain, self.path(stem)])
            if code == 0:
                return None
            if self.loaded(stem) is not None:
                code, out = run(["launchctl", "kickstart", "-k", self.target(stem)])
                return None if code == 0 else out.strip()
            time.sleep(0.5)
        return out.strip()

    def stop(self, stem):
        self.bootout(stem)
        run(["launchctl", "disable", self.target(stem)])

    def restart(self, stem):
        code, out = run(["launchctl", "kickstart", "-k", self.target(stem)])
        return None if code == 0 else out.strip()

    def remove(self, stem):
        self.bootout(stem)
        run(["launchctl", "enable", self.target(stem)])
        try:
            os.remove(self.path(stem))
        except OSError:
            pass


SERVICE = Launchd() if IS_MAC else Systemd()


# ---- Commands ----


def hosts():
    result = []
    if not os.path.isdir(ET_DIR):
        return result
    for entry in sorted(os.listdir(ET_DIR)):
        if not entry.endswith(".json"):
            continue
        path = os.path.join(ET_DIR, entry)
        try:
            settings = json.load(open(path))
        except (OSError, ValueError):
            continue
        if not isinstance(settings, dict) or "version" not in settings:
            continue
        stem = entry[: -len(".json")]
        environment = SERVICE.environment(stem)
        result.append({
            "stem": stem,
            "path": path,
            "settings": settings,
            "profile_dir": environment.get("CLAUDE_CONFIG_DIR"),
            "session_filter": "EVEN_HOSTS_SESSION_FOLDER" in environment,
            "status": SERVICE.status(stem),
            "log_command": SERVICE.log_command(stem),
        })
    return result


def load_settings(stem):
    try:
        return json.load(open(config_path(stem)))
    except (OSError, ValueError):
        fail("No config for %s on this machine." % stem)


def start(stem):
    settings = load_settings(stem)
    port = int(settings.get("port", 3456))
    holder = listener(port)
    if holder:
        if holder["pid"] == SERVICE.status(stem).get("pid"):
            return {"ok": True}
        return {"conflict": {"stem": stem, "port": port, "pid": holder["pid"], "command": holder["command"]}}
    problem = SERVICE.start(stem)
    return {"error": "Couldn't start %s: %s" % (stem, problem)} if problem else {"ok": True}


def save(payload):
    stem = payload["stem"]
    settings = payload["settings"]
    if not os.path.isdir(settings.get("cwd", "")):
        fail("Folder %s doesn't exist on this machine." % settings.get("cwd"))
    problem = SERVICE.check()
    if problem:
        fail(problem)
    found = tools()
    if not found["main_js"] or not found["node"]:
        fail("even-terminal or node isn't on this machine's login-shell PATH.")
    os.makedirs(ET_DIR, mode=0o700, exist_ok=True)
    write_file(config_path(stem), json.dumps(settings, indent=2) + "\n", 0o600)
    environment = {"PATH": search_path(found), "NO_COLOR": "1"}
    if payload.get("profile_dir"):
        environment["CLAUDE_CONFIG_DIR"] = payload["profile_dir"]
    session_filter = payload.get("session_filter")
    if session_filter:
        folder = os.path.join(ET_DIR, "even-hosts")
        os.makedirs(folder, mode=0o700, exist_ok=True)
        for name, contents in session_filter["files"].items():
            write_file(os.path.join(folder, os.path.basename(name)), contents, 0o644)
        environment["NODE_OPTIONS"] = session_filter["node_options"]
        environment["EVEN_HOSTS_SESSION_FOLDER"] = settings["cwd"]
    arguments = [found["node"], found["main_js"], "--config", config_path(stem), "start"]
    SERVICE.install(stem, settings.get("name", stem), arguments, environment)
    return start(stem)


def restart(stem):
    if SERVICE.status(stem).get("active") != "active":
        return start(stem)
    problem = SERVICE.restart(stem)
    return {"error": problem} if problem else {"ok": True}


def remove(payload):
    stem = payload["stem"]
    SERVICE.remove(stem)
    if payload.get("trash"):
        folder = os.path.join(ET_DIR, "removed")
        os.makedirs(folder, mode=0o700, exist_ok=True)
        stamp = time.strftime("%Y%m%d-%H%M%S")
        for path in (config_path(stem), token_path(stem)):
            if os.path.exists(path):
                os.replace(path, os.path.join(folder, "%s-%s" % (stamp, os.path.basename(path))))
    return {"ok": True}


def stop_conflict(payload):
    pid = int(payload["pid"])
    port = int(payload["port"])
    holder = listener(port)
    if not holder or holder["pid"] != pid or "even-terminal" not in holder["command"]:
        fail("PID %d isn't an Even Terminal server on port %d anymore." % (pid, port))
    os.kill(pid, signal.SIGTERM)
    for _ in range(20):
        if not listener(port):
            break
        time.sleep(0.25)
    return start(payload["stem"])


def pairing(stem):
    settings = load_settings(stem)
    try:
        token = open(token_path(stem)).read().strip()
    except OSError:
        fail("No pairing token yet. It's created the first time the host starts.")
    network = settings.get("network") or {}
    mode = network.get("mode")
    if mode == "tailscale":
        _, out = run([tools()["tailscale"] or "tailscale", "ip", "-4"])
        address = next((word for word in out.split() if re.fullmatch(r"\d+\.\d+\.\d+\.\d+", word)), None)
        if not address:
            fail("Tailscale has no IPv4 address on this machine. Is it connected?")
    elif mode == "lan":
        address = private_ipv4()
    elif mode == "interface":
        address = interface_ipv4(network.get("name", ""))
    else:
        address = settings.get("host")
    if not address or address in ("127.0.0.1", "0.0.0.0", "localhost"):
        fail("This host only listens locally. Switch its phone connection to Tailscale or local network.")
    query = [("token", token)]
    if settings.get("name"):
        query.append(("name", settings["name"]))
    return {"url": "http://%s:%d/?%s" % (address, int(settings.get("port", 3456)), urllib.parse.urlencode(query))}


if COMMAND == "probe":
    reply({
        "home": HOME,
        "platform": "darwin" if IS_MAC else "linux",
        "os_name": os_name(),
        "starts_at": SERVICE.boot_mode(),
        "service_problem": SERVICE.check(),
        "tools": tools(),
        "profiles": profiles(),
        "repos": repos(),
        "hosts": hosts(),
    })
elif COMMAND == "save":
    reply(save(PAYLOAD))
elif COMMAND == "start":
    reply(start(PAYLOAD["stem"]))
elif COMMAND == "stop":
    SERVICE.stop(PAYLOAD["stem"])
    reply({"ok": True})
elif COMMAND == "restart":
    reply(restart(PAYLOAD["stem"]))
elif COMMAND == "remove":
    reply(remove(PAYLOAD))
elif COMMAND == "stop_conflict":
    reply(stop_conflict(PAYLOAD))
elif COMMAND == "pairing":
    reply(pairing(PAYLOAD["stem"]))
else:
    fail("Unknown command %s" % COMMAND)
"""#
}
