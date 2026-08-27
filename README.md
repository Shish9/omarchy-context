# Omarchy Context

A context-aware desktop layer for [Omarchy](https://omarchy.org).

Your desktop already knows what is running on it. Omarchy Context reads those
signals — processes, windows, project directories, listening ports, audio
activity — and works out what you are *doing*, then adapts around it.

```
Claude Code + VS Code + a terminal + a git repo   →   💻 Development
Steam + a game + Discord                          →   🎮 Gaming
Blender + a browser + ~/Projects/3D               →   🎨 Creative
Zoom + a live microphone                          →   🎤 Meeting
OBS + a game + a live microphone                  →   🎥 Streaming
```

It is not a launcher. It is a **context engine**: a scoring system, a state
machine with hysteresis, and an allowlisted set of actions — all of it local,
all of it off by default until you say otherwise.

---

## Contents

- [What it does](#what-it-does)
- [Installation](#installation)
- [Uninstallation](#uninstallation)
- [Using it](#using-it)
- [Contexts](#contexts)
- [Context scoring](#context-scoring)
- [Custom contexts](#custom-contexts)
- [The rule engine](#the-rule-engine)
- [Actions](#actions)
- [Configuration](#configuration)
- [CLI](#cli)
- [Privacy](#privacy)
- [Security](#security)
- [Performance](#performance)
- [Architecture](#architecture)
- [Development](#development)
- [Troubleshooting](#troubleshooting)
- [Roadmap](#roadmap)

---

## What it does

**Detects.** A probe reads `/proc` for the processes you own, the compositor for
your open windows, Pipewire for microphone and playback activity, and your
working directories for project markers.

**Scores.** Every context sums the signals that fired and reports a confidence
from 0 to 100%. Detection is never a yes/no: VS Code alone is 20% Development,
VS Code with Claude Code in a git repository is 100%.

**Waits.** A context has to hold the top spot for several seconds before
anything happens, and has to stay weak for half a minute before it is dropped.
Opening Spotify while you work does not turn your desktop into a music player.

**Asks.** The first time a context is detected you get a card with three
buttons: **Switch** once, **Ignore** it, or **Always** activate it from now on.
Choosing *Always* is the entire learning system — no model, no telemetry, one
bit stored locally.

**Adapts.** An active context can switch workspaces, set Do Not Disturb, launch
a configured application, open a URL, or set a volume. Every one of those is off
until you turn it on.

---

## Installation

Requires **Omarchy 4.0 or newer** (the release that introduced the shell plugin
system), plus `python3` and `jq`, which Omarchy already ships.

```bash
git clone https://github.com/Shish9/omarchy-context.git
cd omarchy-context
./install.sh
```

The installer detects Omarchy, validates the plugin against Omarchy's own
manifest schema, copies it into `~/.config/omarchy/plugins/`, installs the CLI
into `~/.local/bin`, enables it over shell IPC, and runs a health check. It
never uses `sudo` and never touches Omarchy core.

Options:

```bash
./install.sh --yes                 # no prompts
./install.sh --keybind             # add SUPER + SHIFT + C for the switcher
./install.sh --section=center      # where the bar indicator goes
```

If the health check reports that the plugin has not answered yet, run
`omarchy restart shell` — a freshly installed service is picked up on the next
shell start.

### Installing by hand

```bash
cp -r manifest.json Service.qml engine ui helpers \
  ~/.config/omarchy/plugins/omarchy-context.engine/
install -m755 bin/omarchy-context ~/.local/bin/
omarchy-shell shell rescanPlugins
omarchy plugin enable omarchy-context.engine --section right
```

### The music bar (optional)

A context that plays music can also have its own now-playing readout: track
title, a live level meter, volume, skip and stop. It ships as a second,
widget-only plugin — Omarchy gives each plugin id exactly one bar widget, and
this one wants its own slot, its own section, and its own off switch.

```bash
./music/install.sh                 # --yes, --section=left|center|right
```

It appears in the bar only while a context is actually playing something, and
hides itself again when the music stops. It plays nothing itself; disabling it
stops the display, never the music.

## Uninstallation

```bash
./uninstall.sh            # removes the plugin and the CLI, keeps your data
./uninstall.sh --purge    # also removes contexts, learned rules, and history
```

Uninstalling removes the engine and, if it is installed, the music bar — only
files this plugin installed. Your contexts and history
live in your own config and state directories and are kept unless you ask for
them to go.

---

## Using it

A small indicator appears in the bar:

```
💻 DEV        ○ AUTO        🎮 GAME        🎥 STREAM
```

| Action | Result |
|---|---|
| Click the indicator | Open the Context panel |
| Middle-click | Open the context switcher |
| Right-click | Force a detection pass |
| `SUPER + SHIFT + C` | Context switcher (if installed with `--keybind`) |

The panel shows the current context and its confidence, every signal that fired
and what it contributed, the other contexts and how close they are, and buttons
for history and settings. Inside it: `h` history, `,` settings, `l` lock,
`r` refresh, `s`/`i`/`a` to answer a pending suggestion.

The switcher is a keyboard-first list. `↵` switches, `⇧↵` locks a context so
detection cannot replace it, `^↵` holds it for two hours, `esc` closes.

---

## Contexts

Nine ship built in. All of them are ordinary data in a JSON file that you can
edit, disable, reorder, or delete.

| Context | Priority | Detects |
|---|---|---|
| 🎥 Streaming | 100 | OBS, streaming apps, microphone, camera, a game |
| 🎤 Meeting | 90 | Zoom, Teams, a meeting tab, live microphone, camera |
| 🎮 Gaming | 80 | Steam, Lutris, Heroic, Wine/Proton, game processes, controllers |
| 💻 Development | 70 | Claude Code, Codex, Gemini, editors, IDEs, terminals, git, Docker, Node/Python/Rust/Go toolchains, localhost servers |
| 🎨 Creative | 60 | Blender, GIMP, Krita, Inkscape, Kdenlive, Resolve, DAWs |
| 📝 Work | 50 | LibreOffice, office suites, mail, working hours *(off by default)* |
| 📚 Research | 40 | Browsers, PDF viewers, note apps, documentation |
| 🎵 Media | 20 | Spotify, VLC, mpv, audio playback, streaming sites |
| 📁 File Management | 10 | File managers, bulk copies, removable drives |

Priority breaks ties that confidence alone would get wrong. Steam plus Spotify
is Gaming, not Media, even though Media is confident — and OBS plus a game is
Streaming, not Gaming.

---

## Context scoring

Each context lists signals worth points. Their sum, divided by the context's
`saturation` (100 by default), is its confidence.

```
Development

  Claude Code running      +40
  Codex running            +40
  VS Code open             +20
  Neovim running           +20
  Terminal open            +10
  Git repository           +15
  localhost dev server     +15
  Node toolchain           +20
  Python toolchain         +15
  Containers               +10
  ─────────────────────────────
  Claude Code + terminal + git = 65%   → not yet
  ... + a localhost server     = 80%   → suggested
```

Signal types:

| Type | Matches |
|---|---|
| `process` | a running process, by resolved executable name |
| `command` | a keyword in the command line of a runtime process |
| `app` | an open window's Wayland `appId` |
| `title` | a substring of an open window's title |
| `port` | something is listening on a local TCP port |
| `project` | a detected project directory carries these markers |
| `path` | a detected project sits at or under this directory |
| `audio` | `mic`, `playback`, or `camera` activity |
| `device` | `controller` or `removable` |
| `game` | a process was heuristically identified as a game |
| `window` | at least `minWindows` windows are open |
| `time` | the clock is inside `from`–`to` (wrapping past midnight is fine) |

### Choosing between contexts

Candidates must clear the **activation threshold** (70% by default). Among
those, the winner is ranked by `confidence + priority × 0.5`, so a high-priority
context does not need to be the most confident one to win, but a low-priority
one cannot win on confidence alone.

### Not flapping

| Control | Default | Meaning |
|---|---|---|
| Activate above | 70% | needed to become a candidate at all |
| Deactivate below | 40% | the active context starts losing its grip |
| Debounce | 8s | a candidate must hold the top spot this long |
| Exit grace | 30s | and stay weak this long before it is dropped |
| Cooldown | 60s | no second automatic switch inside this window |

A build that briefly kills your dev server does not end your Development
context; it dips and recovers.

---

## Custom contexts

Contexts live in `~/.config/omarchy-context/contexts.json`. Editing it is enough
— no source changes, and the shell reloads the file the moment you save it.

Three ways to make one:

**From what is running.** The fastest path — the engine seeds a context from the
tools and project it can already see:

```bash
omarchy-context create "LifeOS" "💻"
```

**From the switcher.** *New from current* does the same thing with a click.

**By hand.**

```jsonc
{
  "id": "lifeos",
  "name": "LifeOS",
  "icon": "💻",
  "label": "LIFEOS",
  "priority": 75,
  "enabled": true,
  "saturation": 100,
  "signals": [
    { "type": "process", "any": ["claude"], "score": 25, "label": "Claude Code" },
    { "type": "app",     "any": ["code"],   "score": 15, "label": "VS Code" },
    { "type": "path",    "any": ["~/Projects/LifeOS"], "score": 35, "label": "LifeOS project" },
    { "type": "port",    "any": [3000],     "score": 15, "label": "localhost:3000" }
  ],
  "rules": [
    { "label": "Agent inside LifeOS",
      "all": ["process:claude", "path:~/Projects/LifeOS"], "score": 20 }
  ],
  "actions": []
}
```

Weight it the way you mean it. If a context is *about a project*, keep the
generic tooling signals below the threshold on their own, so the directory is
what decides — otherwise it will fire on every project you open.

To turn a built-in context off, set `"enabled": false`. Built-ins you delete
from the file come back on the next load; disabling is the reversible way to say
no. Reordering the array does nothing on its own — priority is what orders them.

---

## The rule engine

Signals score independently. Rules score *combinations*, which is how you say
"these two things together mean something the parts do not".

```jsonc
{ "label": "OBS with a live mic",
  "all": ["process:obs", "audio:mic"],
  "score": 15 }

{ "label": "A launcher with a game",
  "any": ["process:steam", "process:lutris", "process:heroic"],
  "all": ["game:any"],
  "score": 15 }
```

`all` conditions must every one hold. `any` needs one of them. A rule with both
needs all of `all` and at least one of `any`. Conditions are `type:value` using
the same types as signals — `process:`, `app:`, `title:`, `port:`, `path:`,
`project:`, `audio:`, `device:`, `game:`. An unrecognised condition never fires,
so a typo makes a rule inert rather than dangerous.

---

## Actions

A context may carry actions. There are eight, and there is deliberately no
"run this command":

| Action | `value` | Gated on |
|---|---|---|
| `workspace` | workspace name or number | Automatically switch workspaces |
| `notifications` | `dnd` or `normal` | Automatically change Do Not Disturb |
| `launch` | a `.desktop` entry id | Automatically launch applications |
| `openUrl` | an `http(s)://` URL | Automatically launch applications |
| `volume` | 0–100 | Automatically change audio |
| `media` | a stream URL, a path in `$HOME`, or a list | Play a context's music |
| `stopMedia` | — | Play a context's music |
| `indicator` | — | always on |

```jsonc
"actions": [
  { "type": "workspace",     "value": "3",   "when": "enter" },
  { "type": "notifications", "value": "dnd", "when": "enter" },
  { "type": "notifications", "value": "normal", "when": "exit" }
]
```

`when` is `enter` (default) or `exit`. Every action is validated before it runs:
workspace names are pattern-checked, desktop entry ids are pattern-checked, URLs
must be `http` or `https`, volumes are clamped. Anything else is ignored.

### Music for a context

The `media` action plays something while a context is active — lofi while you
code, silence while you are in a meeting.

```jsonc
"actions": [
  { "type": "media",
    "when": "enter",
    "volume": 45,
    "value": [
      "https://www.youtube.com/watch?v=4xDzrJKXOOY",
      "https://ice6.somafm.com/groovesalad-256-mp3",
      "~/Music/lofi"
    ] }
]
```

It uses **mpv**, not a browser tab: no window, negligible CPU, and — with
`mpv-mpris` installed, which Omarchy already has — it publishes over MPRIS. So
music a context started appears in Omarchy's own media widget and answers your
media keys like any other player. The Context panel also shows what is playing
with a **Stop** button next to it, so audio is never something you cannot trace
back to a context.

`value` may be a single source or **a list tried in order**. Live streams rot —
a URL that worked last month starts returning "this live stream is not
available" — so if a source *fails* within the first 20 seconds the plugin
moves to the next one. Stopping it yourself is not a failure: mpv exits
cleanly when you ask it to, so the media keys and the media widget stop the
music rather than advancing it. Put a fragile favourite first and something
durable behind it; a direct radio stream needs no `yt-dlp` and effectively
never breaks. If every source fails you get one notification rather than
silence you have to investigate.

A source is either an `http(s)` URL or a path **inside your home directory**.
Nothing else is playable: not `file://`, not a relative path, not one that
climbs out of `$HOME`, not a shell fragment. Spaces in a path are fine — every
source becomes one argument in an argument vector, never a shell word. A
folder is shuffled and looped, a single file is looped. Volume is optional —
omit it and mpv keeps whatever your own configuration says.

Re-entering a context whose music is already playing does **not** restart the
track. Add `{ "type": "stopMedia", "when": "exit" }` if you want the music to
stop when the context does; leave it out and it keeps playing until you stop it
from the media widget, your media keys, or `omarchy-context stop-music`. When a
context lists several sources, `omarchy-context next-music` (or the skip button
in the music bar) moves to the next one by hand.

**Every automation toggle is off after install.** Until you turn one on, the
plugin observes and tells you what it sees, and nothing else.

---

## Configuration

| Path | Holds |
|---|---|
| `~/.config/omarchy/shell.json` | the plugin's settings, inline on its bar entry |
| `~/.config/omarchy-context/contexts.json` | contexts, signals, rules, actions |
| `~/.local/state/omarchy-context/state.json` | learned "always" rules, lock state |
| `~/.local/state/omarchy-context/history.json` | the local timeline |

Settings are edited in the panel (**Settings**), or in Omarchy's own widget
settings UI, or directly in `shell.json`. All three write the same place.

```
General      detection · indicator · bar label · suggestions · notifications
Detection    processes · windows · projects · audio · time
Automation   workspaces · launch apps · audio · music · Do Not Disturb  (all off)
Learning     learn from accepted suggestions
Privacy      store context history
Thresholds   activate % · deactivate % · debounce · detection interval
```

---

## CLI

```bash
omarchy-context status              # what it thinks you are doing, and why
omarchy-context contexts            # every context with its live confidence
omarchy-context history             # the local timeline
omarchy-context activate gaming     # switch now
omarchy-context deactivate          # drop the current context
omarchy-context automatic           # unlock, hand control back to detection
omarchy-context lock development    # detection cannot replace it
omarchy-context unlock
omarchy-context hold gaming 120     # stay here for two hours, then release
omarchy-context create "LifeOS" 💻  # build a context from what is running
omarchy-context panel               # open the panel
omarchy-context switcher            # open the switcher
omarchy-context edit                # contexts.json in $EDITOR
omarchy-context next-music          # skip to the next source of the current context
omarchy-context stop-music          # stop music a context started
omarchy-context refresh             # force a detection pass
omarchy-context clear-history
omarchy-context reset-learning      # forget every learned "always"
```

Add `--json` to `status`, `contexts`, and `history` for machine-readable output.

```
$ omarchy-context status

OMARCHY CONTEXT

Current:
  💻 Development

Confidence:
  94%

Detected:
  ✓ Claude Code
  ✓ Terminal
  ✓ Git repository
  ✓ Node toolchain
  ✓ Agent in a project

Other contexts:
  🎮 Gaming          0%
  🎨 Creative        8%
  📚 Research       12%
  🎵 Media          18%

Automation:
  workspaces      off
  launch apps     off
  audio           off
  notifications   off

Locked:
  no
```

---

## Privacy

Local-first is the point, not a feature.

**Never collected, at all:** keystrokes, screenshots, audio, camera frames,
browser history or page contents, document contents, terminal contents,
clipboard, passwords, file contents, environment variables.

**Read locally, and only to score contexts:** process names of processes you
own; command lines of *runtimes and launchers only* (`node`, `python3`, `wine`,
`steam` — the ones whose name says nothing on its own); working directories of
development and creative tools; open window `appId`s and titles; local TCP
ports in LISTEN state; whether a microphone or output stream is live; whether a
controller or removable drive is present.

**Stored, and only if you leave history on:** a context id and a timestamp per
switch. Nothing about what you were doing inside it.

**Sent anywhere: nothing.** There is no account, no API key, no server, and no
network code. The test suite greps the entire shipped source for network calls
and fails if it finds one:

```bash
./tests/run.sh
```

Turn history off in Settings, or erase it with `omarchy-context clear-history`.

### One honest footnote about the network

If you configure a `media` action with a stream URL, mpv fetches that stream,
and `yt-dlp` contacts the site to resolve it. That is a request, and pretending
otherwise would be dishonest.

What it is not: **no context data is involved**. The plugin does not send what
you are doing, which context is active, what you have open, or anything else —
it hands a URL you wrote down to a media player, exactly as if you had typed
`mpv <url>` yourself. The action is off until you enable it, it ships with no
URL of its own, and a local folder under `~/Music` does the same job with no
network at all.

Everything else in this section stands unconditionally: detection, scoring,
history and learning never touch the network, and there is no code in the plugin
that could.

---

## Security

The plugin runs unsandboxed inside `omarchy-shell`, like every Omarchy plugin.
It is written accordingly.

- **Actions are an allowlist of six.** A context file cannot express "run this
  command", because no such action exists.
- **Nothing is passed to a shell.** Every action executes a fixed argument
  vector, never an interpolated string.
- **Inputs are validated at the boundary.** Workspace names, desktop entry ids,
  URLs and volumes are pattern-checked or clamped before use.
- **No privilege escalation.** No `sudo`, no `pkexec`, no polkit actions.
- **No writes outside its own directories.**
- **The engine performs no I/O.** It is pure functions over a signal snapshot;
  a test asserts it references no file, socket, or import machinery.

It never touches disks, partitions, bootloaders, firewalls, or security
settings, and it deletes nothing.

---

## Performance

The whole plugin is one QML service and one bar widget inside the Quickshell
process Omarchy already runs. No Electron, no Chromium, no daemon, no Python
service.

The probe is a short Python script that reads `/proc` directly — no `ps`, no
`grep`, no shell pipeline — and returns in about **35 ms**. It runs every 5
seconds by default, and the interval **doubles up to 16×** whenever the signal
set comes back unchanged, so an untouched desktop settles to a probe every 80
seconds. Any change snaps it straight back.

Windows and audio are event-driven: the compositor and Pipewire push, nothing
polls them.

---

## Architecture

```
                        OMARCHY CONTEXT
                              │
   ┌──────────────────────────┴──────────────────────────┐
   │                    Service.qml                      │
   │        service plugin · one per session             │
   └──────────────────────────┬──────────────────────────┘
                              │
   DETECTION                  │                    OUTPUT
   ─────────                  │                    ──────
   probe.py      ─┐           │           ┌─  bar indicator
   ToplevelManager─┼→ signals →│→ engine →─┼─  context panel
   Pipewire      ─┤           │           ├─  suggestion card
   projects/ports─┘           │           ├─  switcher overlay
                              │           ├─  allowlisted actions
                              │           └─  IPC → CLI
                              │
                    ┌─────────┴─────────┐
                    │   engine/*.js     │
                    │  Contexts.js      │  what a context is
                    │  Scoring.js       │  signals → confidence
                    │  Engine.js        │  state machine, hysteresis
                    │  Media.js         │  source → argv, validated
                    └───────────────────┘
```

The engine is **plain JavaScript with no I/O and no clock of its own**. Every
tick is handed a signal snapshot and a timestamp. QML imports those files
directly; the Node test suite evals the same files into a sandbox. That is why
the whole engine is testable without a compositor, and why adding a context
never means touching the engine.

The state machine:

```
IDLE ──signal──→ DETECTING ──confident & steady──→ SUGGESTED
                     ↑                                 │
                     │                            user accepts
                     │                                 ↓
                     └──── IDLE ←── EXITING ←──── ACTIVE ←── TRANSITIONING
                            grace     weak
```

| Kind | Entry point | Role |
|---|---|---|
| `service` | `Service.qml` | probes, engine, config, actions, IPC |
| `bar-widget` | `ui/BarWidget.qml` | indicator, panel, suggestion popup |
| `overlay` | `ui/Switcher.qml` | the context switcher |

---

## Development

```bash
./tests/run.sh          # engine, probe, privacy audit, manifest
./tests/run.sh --live   # plus the installed plugin over IPC
node tests/engine.test.js
python3 helpers/probe.py | jq   # see the raw signal snapshot
```

Editing `ui/*.qml` under `~/.config/omarchy/plugins/` hot-reloads on save.
**`Service.qml` does not** — the shell keeps loaded service singletons across a
`rescanPlugins`, so service changes need `omarchy restart shell`.

Watch what the shell thinks of your changes:

```bash
journalctl --user -f | grep -i omarchy-context
```

Adding a context means adding an object to `contexts.json`. Adding a *signal
type* means one `case` in `scoreSignal()` and one in `scConditionHolds()` in
`engine/Scoring.js`, plus whatever the probe needs to collect. The engine itself
does not change.

---

## Troubleshooting

**The indicator is missing.**
`omarchy plugin list` — if it is not enabled, `omarchy plugin enable
omarchy-context.engine --section right`.

**`the Omarchy shell is not running`.**
The CLI talks to `omarchy-shell`. Check with `omarchy-shell shell ping`, then
`omarchy restart shell`.

**`the shell is running but did not answer`.**
Usually a plugin reload holding the IPC thread; retry in a moment. If it
persists, the service failed to load — check
`journalctl --user -n 100 | grep -i context`.

**Nothing is ever detected.**
`omarchy-context status` shows the probe counts at the bottom. Zero processes
means the probe is failing: run `python3
~/.config/omarchy/plugins/omarchy-context.engine/helpers/probe.py` by hand.

**It detects the wrong thing.**
`omarchy-context status` lists every signal that fired and what it contributed.
Lower a score, raise another, or set `"enabled": false` on a context that keeps
winning. Or lock the one you want: `omarchy-context lock development`.

**It switches too eagerly, or not eagerly enough.**
Settings → activation threshold and debounce.

**It asked once and never again.** *Ignore* snoozes a context for 15 minutes.
`omarchy-context reset-learning` clears every learned answer.

**The music does not play.**
Check the toggle first: Settings → *Play a context's music automatically*, off
by default like every automation. Then check the source resolves —
`yt-dlp -g "<url>"` for a stream, or `mpv <path>` for a folder. The shell logs
every source that ends and why: `journalctl --user -f | grep "media source"`.
If every configured source fails you get a notification saying so.

**My edit to `contexts.json` did nothing.**
It has to be valid JSON — an invalid file is refused and the previous contexts
stay loaded. `jq . ~/.config/omarchy-context/contexts.json` will point at the
problem, then `omarchy-context reload`.

---

## Roadmap

Deliberately not built yet. The architecture leaves room for each without a
rewrite.

**v1.1** — richer window detection, workspace automation presets, more
applications, per-context time statistics.

**v1.2** — workflow learning: notice repeated application combinations and offer
to turn them into a context. Statistical, local, no AI.

**v1.3** — an optional local AI layer that can *name* and *describe* a context
("Next.js + Supabase development") from signals the engine already has. Optional
is the point: core detection must keep working offline, forever.

**v2** — portable context profiles, context snapshots and restoration, sharing a
context definition with someone else.

---

## Design principles

1. **Invisible when working.** You should forget it is there.
2. **Helpful when needed.** Surface the right thing at the right moment.
3. **You stay in control.** It never takes the desktop over unasked.
4. **Local first.** No cloud, no account, no network.
5. **Fast.** Near-zero cost while idle.
6. **Extensible.** A new context is data, not code.
7. **Omarchy-native.** It uses Omarchy's plugin contract, its theme tokens, and
   its UI components — because it should feel like part of the desktop, not a
   guest on it.

---

## License

MIT.
