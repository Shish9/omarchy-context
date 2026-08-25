#!/usr/bin/env python3
"""Local signal probe for Omarchy Context.

Reads /proc directly rather than shelling out to `ps aux | grep`, which is both
slower and a false-positive machine (the grep matches its own command line, a
path fragment matches an unrelated binary, a dead process lingers in a stale
listing). Everything here is bounded, read-only, and local:

  * processes owned by this user, deduplicated by resolved executable name
  * TCP ports in LISTEN state, so a dev server is a signal rather than a guess
  * project directories, found by walking up from a process's cwd to a marker
  * game processes, identified by heuristics instead of a hardcoded title list
  * input devices (game controllers) and removable mounts
  * camera use, checked only for processes that could plausibly want a camera

It deliberately does NOT read: command lines of ordinary applications, window
contents, environment variables, file contents, or anything off this machine.
Output is a single JSON object on stdout. Nothing is written to disk, and
nothing is sent anywhere.
"""

import json
import os
import re
import sys

PROC = "/proc"
UID = os.getuid()
HOME = os.path.expanduser("~")

# Command lines are captured only for these: generic runtimes whose process name
# says nothing on its own ("node" could be anything), and launchers whose
# arguments are how a game is recognized at all. Everything else contributes its
# name and nothing more.
CMDLINE_NAMES = {
    "node", "nodejs", "bun", "deno", "python", "python3", "python3.11", "python3.12",
    "python3.13", "ruby", "perl", "java", "electron", "sh", "bash", "zsh", "fish",
    "wine", "wine64", "wine-preloader", "wine64-preloader", "wineserver", "proton",
    "steam", "steamwebhelper", "reaper", "gamescope", "lutris", "heroic", "bottles",
    "npm", "pnpm", "yarn", "uv", "poetry", "cargo", "go", "dotnet", "flatpak",
}

# Interpreters whose real identity is the script they were handed.
INTERPRETERS = {
    "node", "nodejs", "bun", "deno", "python", "python3", "ruby", "perl",
    "sh", "bash", "zsh", "fish", "flatpak", "uv",
}

# Only these get a cwd lookup. A cwd readlink per process is the single most
# expensive thing in this file, and only development and creative tooling has a
# working directory worth interpreting as a project.
CWD_NAMES = {
    "claude", "codex", "gemini", "aider", "opencode", "crush",
    "code", "code-oss", "codium", "vscodium", "cursor", "windsurf", "zed",
    "nvim", "vim", "helix", "hx", "emacs", "kak",
    "foot", "alacritty", "kitty", "ghostty", "wezterm", "wezterm-gui",
    "node", "npm", "pnpm", "yarn", "bun", "deno", "vite", "cargo", "go",
    "python", "python3", "uv", "poetry", "pytest", "ruff",
    "git", "lazygit", "gitui", "jj",
    "blender", "krita", "gimp", "inkscape", "kdenlive", "shotcut",
    "docker", "docker-compose", "podman",
}

# Processes that could legitimately hold a camera. Checking every process's file
# descriptors would be a directory walk per process; checking these is a dozen.
CAMERA_CANDIDATES = {
    "zoom", "zoom.real", "teams", "teams-for-linux", "microsoft-teams",
    "obs", "obs-studio", "discord", "vesktop", "webcord", "armcord",
    "firefox", "chromium", "chrome", "google-chrome", "brave", "brave-browser",
    "cheese", "guvcview", "webcamoid", "skypeforlinux", "slack", "telegram-desktop",
}

# filename -> marker name. A project is whatever carries one of these.
PROJECT_MARKERS = {
    ".git": "git",
    "package.json": "package.json",
    "pyproject.toml": "pyproject.toml",
    "Cargo.toml": "Cargo.toml",
    "go.mod": "go.mod",
    "pubspec.yaml": "pubspec.yaml",
    "compose.yaml": "compose.yaml",
    "compose.yml": "compose.yaml",
    "docker-compose.yml": "compose.yaml",
    "docker-compose.yaml": "compose.yaml",
    "Gemfile": "Gemfile",
    "pom.xml": "pom.xml",
    "build.gradle": "build.gradle",
    "build.gradle.kts": "build.gradle",
    "Makefile": "Makefile",
    "CMakeLists.txt": "CMakeLists.txt",
    "flake.nix": "flake.nix",
    "mix.exs": "mix.exs",
    "composer.json": "composer.json",
}

# Extensions that make a directory a creative project rather than a code one.
CREATIVE_EXTENSIONS = {".blend": "blend", ".kra": "kra", ".xcf": "xcf", ".psd": "psd"}

# Directories a project search must never climb past.
PROJECT_STOPS = {HOME, "/", "/tmp", "/run", "/usr", "/etc", "/var"}

GAME_LAUNCHERS = {"steam", "steamwebhelper", "lutris", "heroic", "bottles", "gamescope",
                  "gamemoderun", "gamemoded", "wine", "wineserver", "proton"}

# Names that look like game processes but are the launcher's own plumbing.
GAME_NOISE = {
    "steam", "steamwebhelper", "steamerrorreporter", "steamservice", "reaper",
    "srt-logger", "pressure-vessel-adverb", "pv-bwrap", "proton", "wineserver",
    "wine", "wine64", "winedevice.exe", "services.exe", "explorer.exe",
    "rpcss.exe", "plugplay.exe", "svchost.exe", "conhost.exe", "tabtip.exe",
    "lutris", "heroic", "bottles", "gamescope", "gamemoded", "start.exe",
}

MAX_CMDLINE = 200
MAX_PROJECTS = 8
MAX_CWD_LOOKUPS = 60
MAX_PORTS = 40


# Interpreters ship as versioned binaries -- /usr/bin/python3.14, node22,
# ruby3.3 -- so the executable's basename is a moving target that no context
# file should have to enumerate. Collapse those to the name people actually
# write down.
VERSIONED_NAME = re.compile(r"^(python|ruby|perl|php|lua|pypy|node|gjs|erl)(\d[\d.]*)$")


def canonical_name(name):
    match = VERSIONED_NAME.match(name)
    if not match:
        return name
    stem, version = match.group(1), match.group(2)
    if stem == "python":
        return "python3" if version.startswith("3") else "python"
    return stem


def read_text(path, limit=4096):
    try:
        with open(path, "rb") as handle:
            return handle.read(limit).decode("utf-8", "replace")
    except (OSError, UnicodeDecodeError):
        return ""


def read_cmdline(pid):
    raw = read_text("%s/%d/cmdline" % (PROC, pid), MAX_CMDLINE * 4)
    if not raw:
        return []
    return [part for part in raw.split("\0") if part]


def resolve_exe(pid):
    try:
        return os.readlink("%s/%d/exe" % (PROC, pid))
    except OSError:
        return ""


def resolve_cwd(pid):
    try:
        return os.readlink("%s/%d/cwd" % (PROC, pid))
    except OSError:
        return ""


def owned_by_user(pid):
    try:
        return os.stat("%s/%d" % (PROC, pid)).st_uid == UID
    except OSError:
        return False


# Flags that swallow the argument after them. Without this, the code passed to
# `node -e "..."` would be mistaken for a script name and registered as a
# running process -- exactly the class of false positive this probe exists to
# avoid.
VALUE_FLAGS = {"-e", "-c", "-p", "-m", "--eval", "--print", "--require", "-r", "--module"}

SCRIPT_NAME_RE = re.compile(r"^[A-Za-z0-9._+-]{1,64}$")


def script_name(argv):
    """The identity of `python3 manage.py runserver` is manage.py, not python3."""
    skip_next = False
    for arg in argv[1:]:
        if skip_next:
            skip_next = False
            continue
        if arg in VALUE_FLAGS:
            # An inline program follows, not a script: this interpreter has no
            # script identity at all.
            return ""
        if arg.startswith("-"):
            if "=" not in arg:
                skip_next = arg in VALUE_FLAGS
            continue
        base = os.path.basename(arg)
        if base and SCRIPT_NAME_RE.match(base) and base not in (".", ".."):
            return base
        return ""
    return ""


def looks_like_game(name, exe, argv, parent_names):
    lowered = name.lower()
    if lowered in GAME_NOISE:
        return False
    haystack = (exe + " " + " ".join(argv)).lower()
    if "steamapps/common" in haystack or "/steamapps/" in haystack:
        return True
    if lowered.endswith(".exe"):
        return True
    if "proton" in haystack and ".exe" in haystack:
        return True
    for parent in parent_names:
        if parent.lower() in GAME_LAUNCHERS:
            # A child of a launcher that is not the launcher's own plumbing.
            return lowered not in GAME_NOISE and not lowered.startswith("steam")
    return False


def listening_ports():
    """Local TCP sockets in state 0A (LISTEN), from both stacks."""
    ports = set()
    for table in ("tcp", "tcp6"):
        content = read_text("/proc/net/%s" % table, 262144)
        for line in content.splitlines()[1:]:
            fields = line.split()
            if len(fields) < 4 or fields[3] != "0A":
                continue
            local = fields[1]
            if ":" not in local:
                continue
            try:
                ports.add(int(local.rsplit(":", 1)[1], 16))
            except ValueError:
                continue
    return sorted(ports)[:MAX_PORTS]


def project_for(path):
    """Walk up from a working directory to the nearest project root."""
    current = os.path.realpath(path) if path else ""
    if not current or not current.startswith(HOME) or current == HOME:
        return None
    for _ in range(6):
        if current in PROJECT_STOPS or current == "/":
            return None
        try:
            entries = os.listdir(current)
        except OSError:
            return None
        markers = []
        for entry in entries:
            marker = PROJECT_MARKERS.get(entry)
            if marker and marker not in markers:
                markers.append(marker)
        for entry in entries[:400]:
            extension = os.path.splitext(entry)[1].lower()
            creative = CREATIVE_EXTENSIONS.get(extension)
            if creative and creative not in markers:
                markers.append(creative)
        if markers:
            return {
                "path": current,
                "name": os.path.basename(current),
                "markers": sorted(markers),
                "isGit": "git" in markers,
            }
        parent = os.path.dirname(current)
        if parent == current:
            return None
        current = parent
    return None


def uses_camera(pid):
    fd_dir = "%s/%d/fd" % (PROC, pid)
    try:
        for entry in os.listdir(fd_dir):
            try:
                target = os.readlink("%s/%s" % (fd_dir, entry))
            except OSError:
                continue
            if target.startswith("/dev/video"):
                return True
    except OSError:
        return False
    return False


def controller_present():
    for directory in ("/dev/input/by-id", "/dev/input/by-path"):
        try:
            for entry in os.listdir(directory):
                lowered = entry.lower()
                if "joystick" in lowered or "gamepad" in lowered:
                    return True
        except OSError:
            continue
    try:
        for entry in os.listdir("/dev/input"):
            if entry.startswith("js"):
                return True
    except OSError:
        pass
    return False


def removable_mounted():
    content = read_text("/proc/mounts", 65536)
    for line in content.splitlines():
        fields = line.split()
        if len(fields) < 2:
            continue
        target = fields[1]
        if target.startswith("/run/media/") or target.startswith("/media/") or target.startswith("/mnt/"):
            return True
    return False


def collect():
    pids = []
    try:
        for entry in os.listdir(PROC):
            if entry.isdigit():
                pids.append(int(entry))
    except OSError:
        return {}

    raw = {}
    for pid in pids:
        if not owned_by_user(pid):
            continue
        stat_fields = read_text("%s/%d/stat" % (PROC, pid), 512)
        ppid = 0
        if stat_fields:
            # comm can contain spaces and parentheses; the fields after the
            # final ')' are state and then ppid.
            tail = stat_fields.rsplit(")", 1)[-1].split()
            if len(tail) >= 2:
                try:
                    ppid = int(tail[1])
                except ValueError:
                    ppid = 0
        comm = read_text("%s/%d/comm" % (PROC, pid), 128).strip()
        exe = resolve_exe(pid)
        name = canonical_name(os.path.basename(exe) if exe else comm)
        if not name:
            continue
        raw[pid] = {"pid": pid, "ppid": ppid, "name": name, "exe": exe, "comm": comm}

    processes = {}
    projects = {}
    games = set()
    camera = False
    seen_cwds = set()
    cwd_lookups = [0]

    for pid, entry in raw.items():
        name = entry["name"]
        argv = []
        if name in CMDLINE_NAMES or "steamapps" in entry["exe"] or name.lower().endswith(".exe"):
            argv = read_cmdline(pid)

        # An interpreter is renamed after the script it is running, so that
        # `node .../vite/bin/vite.js` registers as vite rather than as node.
        if name in INTERPRETERS and argv:
            derived = script_name(argv)
            if derived and derived != name:
                stem = derived[:-3] if derived.endswith(".js") else derived
                stem = stem[:-3] if stem.endswith(".py") else stem
                if stem:
                    key = stem
                    if key not in processes:
                        processes[key] = {"name": key, "cmdline": "", "cwd": "", "count": 0}
                    processes[key]["count"] += 1

        record = processes.get(name)
        if record is None:
            record = {"name": name, "cmdline": "", "cwd": "", "count": 0}
            processes[name] = record
        record["count"] += 1

        if argv and not record["cmdline"]:
            record["cmdline"] = " ".join(argv)[:MAX_CMDLINE]

        # Every process of an interesting name gets its working directory read,
        # not just the first one under that name: three `python3` processes are
        # usually three different jobs, and stopping at the first would hide the
        # one that is actually sitting in a project. The seen-set keeps repeated
        # directories from being walked twice, and the cap bounds the work.
        if name in CWD_NAMES and cwd_lookups[0] < MAX_CWD_LOOKUPS:
            cwd = resolve_cwd(pid)
            cwd_lookups[0] += 1
            if cwd:
                if not record["cwd"]:
                    record["cwd"] = cwd
                if cwd not in seen_cwds:
                    seen_cwds.add(cwd)
                    found = project_for(cwd)
                    if found and found["path"] not in projects and len(projects) < MAX_PROJECTS:
                        projects[found["path"]] = found

        if name in CAMERA_CANDIDATES and not camera:
            camera = uses_camera(pid)

    # Games need the parent chain, so they are resolved in a second pass once
    # every process name is known.
    names_by_pid = {pid: entry["name"] for pid, entry in raw.items()}
    for pid, entry in raw.items():
        parents = []
        cursor = entry["ppid"]
        for _ in range(4):
            if cursor not in names_by_pid:
                break
            parents.append(names_by_pid[cursor])
            cursor = raw[cursor]["ppid"]
        argv = read_cmdline(pid) if (entry["name"].lower().endswith(".exe")
                                     or "steamapps" in entry["exe"]
                                     or any(p.lower() in GAME_LAUNCHERS for p in parents)) else []
        if looks_like_game(entry["name"], entry["exe"], argv, parents):
            games.add(entry["name"])

    return {
        "processes": sorted(processes.values(), key=lambda item: item["name"]),
        "ports": listening_ports(),
        "projects": list(projects.values()),
        "games": sorted(games)[:5],
        "devices": {
            "controller": controller_present(),
            "removable": removable_mounted(),
        },
        "camera": camera,
    }


def main():
    try:
        payload = collect()
    except Exception as error:  # a probe must never take the shell down with it
        payload = {"error": str(error), "processes": [], "ports": [], "projects": [],
                   "games": [], "devices": {}, "camera": False}
    json.dump(payload, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
