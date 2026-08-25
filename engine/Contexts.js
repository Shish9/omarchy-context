// Built-in context catalogue.
//
// Plain ES5-compatible JavaScript with no module syntax: QML imports this file
// directly (`import "Contexts.js" as Contexts`) and the Node test harness evals
// it into a sandbox. Keep it free of QML and Node specifics.
//
// A context is data, not code. Everything the engine needs to detect it lives
// in `signals` and `rules`, so adding a context -- built-in or user-defined --
// never touches the engine.
//
// Signal types (see Scoring.js for the matchers):
//   process  any:[names]      a running process, matched on name/exe/cmdline token
//   app      any:[appIds]     an open window, matched on Wayland appId / X11 class
//   title    any:[substrings] an open window title contains one of these
//   port     any:[numbers]    something is listening on one of these local ports
//   project  markers:[names]  a detected project directory carries these markers
//   path     any:[paths]      a detected project sits under one of these paths
//   audio    state:mic|playback|camera
//   device   device:controller
//   game     -                a process was heuristically identified as a game
//   time     from:"HH:MM" to:"HH:MM"
//
// `saturation` is the signal total that counts as 100% confidence. A context
// scoring 40 of a 100-point saturation reports 40%.

function builtinContexts() {
  return [
    {
      id: "development",
      name: "Development",
      icon: "💻",
      label: "DEV",
      priority: 70,
      enabled: true,
      saturation: 100,
      signals: [
        { type: "process", any: ["claude"], score: 40, label: "Claude Code" },
        { type: "process", any: ["codex"], score: 40, label: "Codex" },
        { type: "process", any: ["gemini"], score: 30, label: "Gemini CLI" },
        { type: "process", any: ["aider", "opencode", "crush"], score: 30, label: "AI coding agent" },
        { type: "app", any: ["code", "code-oss", "vscodium", "cursor", "windsurf"], score: 20, label: "VS Code" },
        { type: "process", any: ["nvim", "vim", "helix", "hx", "emacs"], score: 20, label: "Editor" },
        { type: "app", any: ["jetbrains-idea", "jetbrains-pycharm", "jetbrains-webstorm", "jetbrains-goland", "jetbrains-rustrover", "zed"], score: 20, label: "IDE" },
        { type: "app", any: ["foot", "alacritty", "kitty", "ghostty", "wezterm", "org.wezfurlong.wezterm"], score: 10, label: "Terminal" },
        { type: "project", markers: ["git"], score: 15, label: "Git repository" },
        { type: "port", any: [3000, 3001, 4000, 4200, 5000, 5173, 5174, 8000, 8080, 8081, 9000], score: 15, label: "localhost dev server" },
        { type: "process", any: ["node", "npm", "pnpm", "yarn", "bun", "deno", "vite", "webpack", "next"], score: 20, label: "Node toolchain" },
        { type: "process", any: ["python", "python3", "uv", "poetry", "ruff", "pytest"], score: 15, label: "Python toolchain" },
        { type: "process", any: ["cargo", "rustc", "go", "gopls", "zig", "dotnet", "mvn", "gradle"], score: 15, label: "Compiler toolchain" },
        { type: "process", any: ["docker", "dockerd", "podman", "containerd"], score: 10, label: "Containers" },
        { type: "project", markers: ["package.json", "pyproject.toml", "Cargo.toml", "go.mod", "pubspec.yaml", "compose.yaml"], score: 10, label: "Project manifest" }
      ],
      rules: [
        { label: "Agent in a project", all: ["process:claude", "project:git"], score: 15 },
        { label: "Editor plus terminal", all: ["app:code", "app:foot"], score: 5 }
      ],
      actions: []
    },

    {
      id: "gaming",
      name: "Gaming",
      icon: "🎮",
      label: "GAME",
      priority: 80,
      enabled: true,
      saturation: 100,
      signals: [
        { type: "game", score: 60, label: "Game running" },
        { type: "process", any: ["steam", "steamwebhelper"], score: 25, label: "Steam" },
        { type: "process", any: ["lutris", "heroic", "bottles", "gamescope", "gamemoderun", "gamemoded"], score: 25, label: "Game launcher" },
        { type: "process", any: ["wine", "wineserver", "proton", "wine64-preloader", "wine-preloader"], score: 20, label: "Wine/Proton" },
        { type: "process", any: ["discord", "vesktop", "webcord", "armcord"], score: 10, label: "Discord" },
        { type: "device", device: "controller", score: 10, label: "Controller connected" },
        { type: "process", any: ["spotify"], score: 5, label: "Spotify" }
      ],
      rules: [
        { label: "Launcher with a game", any: ["process:steam", "process:lutris", "process:heroic"], all: ["game:any"], score: 15 }
      ],
      actions: []
    },

    {
      id: "creative",
      name: "Creative",
      icon: "🎨",
      label: "CREATE",
      priority: 60,
      enabled: true,
      saturation: 100,
      signals: [
        { type: "process", any: ["blender"], score: 70, label: "Blender" },
        { type: "process", any: ["gimp", "gimp-2.10", "krita", "inkscape"], score: 70, label: "Graphics editor" },
        { type: "process", any: ["kdenlive", "shotcut", "resolve", "davinci-resolve", "olive-editor"], score: 70, label: "Video editor" },
        { type: "process", any: ["darktable", "rawtherapee", "digikam"], score: 60, label: "Photo editor" },
        { type: "process", any: ["ardour", "audacity", "reaper", "lmms", "bitwig-studio"], score: 60, label: "Audio workstation" },
        { type: "process", any: ["figma-linux", "penpot"], score: 30, label: "Design tool" },
        { type: "project", markers: ["blend", "kra", "xcf"], score: 20, label: "Creative project files" },
        { type: "app", any: ["firefox", "chromium", "google-chrome", "brave-browser", "zen"], score: 5, label: "Browser" }
      ],
      rules: [],
      actions: []
    },

    {
      id: "media",
      name: "Media",
      icon: "🎵",
      label: "MEDIA",
      priority: 20,
      enabled: true,
      saturation: 100,
      signals: [
        { type: "process", any: ["spotify", "tidal", "tidal-hifi", "youtube-music", "rhythmbox", "lollypop", "amberol"], score: 45, label: "Music player" },
        { type: "process", any: ["vlc", "mpv", "celluloid", "totem", "haruna"], score: 55, label: "Video player" },
        { type: "audio", state: "playback", score: 30, label: "Audio playing" },
        { type: "title", any: ["youtube", "netflix", "twitch", "spotify"], score: 20, label: "Streaming site open" }
      ],
      rules: [],
      actions: []
    },

    {
      id: "research",
      name: "Research",
      icon: "📚",
      label: "RESEARCH",
      priority: 40,
      enabled: true,
      saturation: 100,
      signals: [
        { type: "app", any: ["firefox", "chromium", "google-chrome", "brave-browser", "zen", "librewolf"], score: 25, label: "Browser" },
        { type: "process", any: ["zathura", "evince", "okular", "sioyek", "papers", "mupdf", "xpdf"], score: 40, label: "PDF viewer" },
        { type: "process", any: ["obsidian", "logseq", "zotero", "anytype", "joplin", "notesnook"], score: 40, label: "Notes / reference manager" },
        { type: "title", any: [".pdf", "docs.", "documentation", "wikipedia", "arxiv"], score: 20, label: "Documentation open" },
        { type: "window", minWindows: 4, score: 10, label: "Many windows open" }
      ],
      rules: [
        { label: "Reading with notes", all: ["process:obsidian", "app:firefox"], score: 15 }
      ],
      actions: []
    },

    {
      id: "meeting",
      name: "Meeting",
      icon: "🎤",
      label: "MEETING",
      priority: 90,
      enabled: true,
      saturation: 100,
      signals: [
        { type: "process", any: ["zoom", "zoom.real"], score: 55, label: "Zoom" },
        { type: "process", any: ["teams", "teams-for-linux", "microsoft-teams"], score: 55, label: "Microsoft Teams" },
        { type: "title", any: ["meet.google.com", "zoom.us", "teams.microsoft.com", "whereby.com", "jitsi"], score: 45, label: "Meeting tab open" },
        { type: "audio", state: "mic", score: 35, label: "Microphone active" },
        { type: "audio", state: "camera", score: 20, label: "Camera in use" },
        { type: "process", any: ["discord", "vesktop"], score: 10, label: "Discord" }
      ],
      rules: [
        { label: "Conferencing app with a live mic", any: ["process:zoom", "process:teams", "title:meet.google.com"], all: ["audio:mic"], score: 20 }
      ],
      actions: []
    },

    {
      id: "streaming",
      name: "Streaming",
      icon: "🎥",
      label: "STREAM",
      priority: 100,
      enabled: true,
      saturation: 100,
      signals: [
        { type: "process", any: ["obs", "obs-studio"], score: 60, label: "OBS Studio" },
        { type: "process", any: ["streamlabs", "restream"], score: 50, label: "Streaming app" },
        { type: "audio", state: "mic", score: 20, label: "Microphone active" },
        { type: "audio", state: "camera", score: 10, label: "Camera in use" },
        { type: "game", score: 15, label: "Game running" },
        { type: "app", any: ["firefox", "chromium", "google-chrome", "brave-browser"], score: 5, label: "Browser" }
      ],
      rules: [
        { label: "OBS with a live mic", all: ["process:obs", "audio:mic"], score: 15 }
      ],
      actions: []
    },

    {
      id: "work",
      name: "Work",
      icon: "📝",
      label: "WORK",
      priority: 50,
      enabled: false,
      saturation: 100,
      signals: [
        { type: "process", any: ["soffice", "soffice.bin", "libreoffice", "lowriter", "localc", "loimpress"], score: 50, label: "LibreOffice" },
        { type: "process", any: ["onlyoffice-desktopeditors", "wps", "et", "wpp"], score: 50, label: "Office suite" },
        { type: "title", any: ["docs.google.com", "sheets.google.com", "notion.so", "airtable"], score: 30, label: "Office document open" },
        { type: "process", any: ["thunderbird", "evolution", "geary", "betterbird"], score: 25, label: "Mail client" },
        { type: "time", from: "08:00", to: "17:00", score: 10, label: "Working hours" }
      ],
      rules: [],
      actions: []
    },

    {
      id: "files",
      name: "File Management",
      icon: "📁",
      label: "FILES",
      priority: 10,
      enabled: true,
      saturation: 100,
      temporary: true,
      signals: [
        { type: "process", any: ["nautilus", "thunar", "dolphin", "nemo", "pcmanfm", "yazi", "ranger", "lf"], score: 50, label: "File manager" },
        { type: "process", any: ["rsync", "rclone", "borg", "restic", "tar", "unzip", "7z"], score: 30, label: "Bulk file operation" },
        { type: "device", device: "removable", score: 30, label: "Removable drive mounted" }
      ],
      rules: [],
      actions: []
    }
  ];
}
