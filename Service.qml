import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Pipewire

import "engine/Contexts.js" as Contexts
import "engine/Scoring.js" as Scoring
import "engine/Engine.js" as EngineCore
import "engine/Media.js" as Media

// Omarchy Context — the headless half.
//
// This is the plugin's `service` entry point: one instance for the whole
// session, loaded by the shell before any UI exists and outliving every panel.
// It owns the signal probes, the Context Engine, the config and state files,
// the allowlisted actions, and the IPC surface the CLI talks to. The bar widget
// and the switcher overlay are views onto `snapshot` and nothing more.
//
// Nothing here opens a socket, resolves a hostname, or writes outside
// ~/.config/omarchy-context and ~/.local/state/omarchy-context.
Item {
  id: service

  // Injected by the shell host.
  property var shell: null
  property var manifest: null
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")

  readonly property string home: Quickshell.env("HOME")
  readonly property string configDir: home + "/.config/omarchy-context"
  readonly property string stateDir: home + "/.local/state/omarchy-context"
  readonly property string contextsPath: configDir + "/contexts.json"
  readonly property string statePath: stateDir + "/state.json"
  readonly property string historyPath: stateDir + "/history.json"
  readonly property string probePath: (manifest && manifest.__sourceDir ? manifest.__sourceDir : "")
    + "/helpers/probe.py"

  // ------------------------------------------------------------ engine state

  property var engine: null
  property var snapshot: ({ state: "IDLE", enabled: true, active: null, locked: "", suggestion: null, results: [] })
  property var customContexts: []
  property var history: []
  property bool ready: false
  property string lastError: ""

  // Mirrors of the shell.json settings the bar widget hands over. Defaults here
  // keep the engine sane for the window between service load and widget mount.
  property var widgetSettings: ({})

  signal detectionUpdated()
  signal panelRequested()
  signal switcherRequested()

  // ------------------------------------------------------------- raw signals

  property var probeData: ({ processes: [], ports: [], projects: [], games: [], devices: {}, camera: false })
  readonly property var toplevels: ToplevelManager.toplevels ? ToplevelManager.toplevels.values : []
  readonly property var audioNodes: Pipewire.nodes ? Pipewire.nodes.values : []

  // A microphone is "active" when some application holds a live capture stream
  // that is not muted. This is stream metadata from Pipewire; no audio is read.
  readonly property bool micActive: {
    if (!setting("detectAudio", true)) return false
    for (var i = 0; i < audioNodes.length; i++) {
      var node = audioNodes[i]
      if (node && node.isStream && node.isSink === false && !(node.audio && node.audio.muted)) return true
    }
    return false
  }

  // Audio playing counts as a signal -- unless it is our own. A context that
  // starts music would otherwise raise the Media score on the next tick, and
  // the engine would be reacting to its own output. Priority already keeps
  // Media from displacing Development, but a detector that believes its own
  // noise is wrong even when the ranking hides it, so the plugin's own stream
  // is skipped.
  //
  // Skipped, specifically -- not subtracted. Counting the streams and taking
  // one off whenever our player was running discounted a stream whether or not
  // ours was among them: for the seconds yt-dlp spends resolving a URL, mpv has
  // no stream yet, and the one going missing was the user's own music. The pid
  // says which node is really ours.
  readonly property bool playbackActive: {
    if (!setting("detectAudio", true)) return false
    var ownPid = service.mediaPlaying ? Number(mediaPlayer.processId || 0) : 0
    var spentMaybe = false
    for (var i = 0; i < audioNodes.length; i++) {
      var node = audioNodes[i]
      if (!node || !node.isStream || node.isSink !== true) continue
      if (node.audio && node.audio.muted) continue
      if (ownPid > 0) {
        var whose = Media.mediaNodeOwnership(node.properties, ownPid, service.mediaProcessName)
        if (whose === "own") continue
        // At most one unidentifiable stream is written off as ours. A second
        // one really is a second player, and that is evidence.
        if (whose === "maybe" && !spentMaybe) { spentMaybe = true; continue }
      }
      return true
    }
    return false
  }

  function setting(name, fallback) {
    var value = widgetSettings ? widgetSettings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  // Called by the bar widget whenever shell.json changes, so the native Omarchy
  // settings UI is the single place these toggles are edited.
  function applySettings(next) {
    widgetSettings = next || ({})
    if (engine) {
      engine.setSettings(settingsForEngine())
      scheduleTick()
    }
  }

  function settingsForEngine() {
    return {
      enabled: setting("detection", true) === true,
      detection: {
        processes: setting("detectProcesses", true) === true,
        windows: setting("detectWindows", true) === true,
        projects: setting("detectProjects", true) === true,
        audio: setting("detectAudio", true) === true,
        time: setting("detectTime", true) === true
      },
      thresholds: {
        activate: Number(setting("activateThreshold", 70)),
        exit: Number(setting("exitThreshold", 40)),
        debounceMs: Number(setting("debounceSec", 8)) * 1000,
        exitGraceMs: 30000,
        cooldownMs: 60000,
        priorityWeight: 0.5
      },
      suggestions: { enabled: setting("suggestions", true) === true, snoozeMs: 900000 },
      learning: { enabled: setting("learnAccepted", true) === true, autoAfterAccepts: 3 },
      automation: {
        workspaces: setting("autoWorkspace", false) === true,
        launchApps: setting("autoLaunch", false) === true,
        closeApps: false,
        audio: setting("autoAudio", false) === true,
        media: setting("autoMedia", false) === true,
        notifications: setting("autoNotifications", false) === true
      },
      privacy: { history: setting("history", true) === true, localOnly: true },
      ui: { indicator: setting("showIndicator", true) === true, notifications: setting("notifications", true) === true }
    }
  }

  // ------------------------------------------------------------------ startup

  Component.onCompleted: {
    engine = EngineCore.createEngine({
      home: service.home,
      scoreAll: Scoring.scoreAll,
      bestCandidate: Scoring.bestCandidate,
      resultFor: Scoring.resultFor
    })
    engine.setContexts(Contexts.builtinContexts())
    engine.setSettings(settingsForEngine())
    mkdirs.running = true
  }

  Process {
    id: mkdirs
    command: ["mkdir", "-p", service.configDir, service.stateDir]
    onExited: {
      contextsFile.reload()
      stateFile.reload()
      historyFile.reload()
      service.ready = true
      service.scheduleTick()
    }
  }

  // ------------------------------------------------------------- persistence

  // contexts.json is the user's file: built-in contexts can be edited, disabled
  // or reordered there, and custom contexts are appended to it. It is watched,
  // so an edit in $EDITOR takes effect without restarting anything.
  FileView {
    id: contextsFile
    path: service.contextsPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: service.loadContexts(text())
    onLoadFailed: service.writeDefaultContexts()
    onFileChanged: reload()
  }

  FileView {
    id: stateFile
    path: service.statePath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: service.loadState(text())
    onLoadFailed: service.loadState("")
  }

  FileView {
    id: historyFile
    path: service.historyPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: service.loadHistory(text())
    onLoadFailed: service.loadHistory("")
  }

  function writeDefaultContexts() {
    var payload = { version: 1, contexts: Contexts.builtinContexts() }
    contextsFile.setText(JSON.stringify(payload, null, 2) + "\n")
    loadContexts(JSON.stringify(payload))
  }

  // Built-ins are the base layer; the file only carries overrides and custom
  // contexts. A built-in the user has edited wins, a built-in the user deleted
  // from the file comes back on the next load — deleting is done by setting
  // `enabled: false`, which is reversible and visible.
  function loadContexts(raw) {
    var parsed = null
    try { parsed = raw ? JSON.parse(raw) : null } catch (error) {
      service.lastError = "contexts.json is not valid JSON: " + error
      console.warn("omarchy-context:", service.lastError)
      return
    }
    if (!parsed || !Array.isArray(parsed.contexts)) { writeDefaultContexts(); return }

    var merged = []
    var seen = ({})
    var builtins = Contexts.builtinContexts()
    for (var i = 0; i < parsed.contexts.length; i++) {
      var entry = parsed.contexts[i]
      if (!entry || !entry.id) continue
      seen[entry.id] = true
      merged.push(entry)
    }
    for (var b = 0; b < builtins.length; b++) {
      if (!seen[builtins[b].id]) merged.push(builtins[b])
    }
    service.customContexts = merged
    if (engine) {
      engine.setContexts(merged)
      scheduleTick()
    }
    service.lastError = ""
  }

  function persistContexts() {
    contextsFile.setText(JSON.stringify({ version: 1, contexts: service.customContexts }, null, 2) + "\n")
  }

  function loadState(raw) {
    var parsed = null
    try { parsed = raw ? JSON.parse(raw) : null } catch (error) { parsed = null }
    if (!engine) return
    engine.setLearning((parsed && parsed.learning) || {})
    if (parsed && parsed.locked && engine.contextById(parsed.locked))
      engine.lock(parsed.locked, Date.now())
    publish()
  }

  function persistState() {
    if (!engine) return
    stateFile.setText(JSON.stringify({
      version: 1,
      learning: engine.learning,
      locked: engine.lockedId
    }, null, 2) + "\n")
  }

  function loadHistory(raw) {
    var parsed = null
    try { parsed = raw ? JSON.parse(raw) : null } catch (error) { parsed = null }
    service.history = (parsed && Array.isArray(parsed.entries)) ? parsed.entries : []
  }

  // History records a context id and a timestamp. Nothing else — no window
  // titles, no paths, no process names, no durations of individual apps.
  function recordHistory(id, confidence, manual) {
    if (setting("history", true) !== true) return
    var context = engine ? engine.contextById(id) : null
    var next = service.history.slice(0)
    next.unshift({
      at: Date.now(),
      id: id,
      name: context ? context.name : id,
      icon: context ? context.icon : "",
      confidence: Number(confidence || 0),
      manual: manual === true
    })
    service.history = next.slice(0, 200)
    historyFile.setText(JSON.stringify({ version: 1, entries: service.history }, null, 2) + "\n")
  }

  function clearHistory() {
    service.history = []
    historyFile.setText(JSON.stringify({ version: 1, entries: [] }, null, 2) + "\n")
  }

  // ---------------------------------------------------------------- the probe

  Process {
    id: probe
    command: ["python3", service.probePath]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = null
        try { parsed = JSON.parse(text) } catch (error) { parsed = null }
        if (parsed) service.probeData = parsed
        service.runTick()
      }
    }
  }

  // Detection is a poll, but a cheap and adaptive one: the probe costs a few
  // tens of milliseconds, and the interval doubles (to a ceiling) whenever the
  // signal set comes back unchanged, so an untouched desktop settles into
  // near-zero work. Any state change snaps it back to the configured rate.
  property string lastFingerprint: ""
  property int idleStreak: 0

  readonly property int baseIntervalMs: Math.max(2000, Number(setting("pollIntervalSec", 5)) * 1000)

  Timer {
    id: pollTimer
    interval: service.baseIntervalMs
    repeat: true
    running: service.ready && service.setting("detection", true) === true
    triggeredOnStart: true
    onTriggered: {
      if (probe.running) return
      if (service.probePath === "/helpers/probe.py") return
      probe.running = true
    }
  }

  function scheduleTick() {
    service.idleStreak = 0
    pollTimer.interval = service.baseIntervalMs
    if (service.ready) Qt.callLater(service.runTick)
  }

  // Windows come from the compositor, not the probe: appId and title only, and
  // only while `detectWindows` is on.
  function windowSignals() {
    if (setting("detectWindows", true) !== true) return []
    var out = []
    for (var i = 0; i < toplevels.length; i++) {
      var toplevel = toplevels[i]
      if (!toplevel) continue
      out.push({ appId: String(toplevel.appId || ""), title: String(toplevel.title || "") })
    }
    return out
  }

  function discountOwnMedia(processes) {
    if (!service.mediaPlaying || !service.mediaProcessName) return processes
    return Media.mediaDiscountOwnPlayer(processes, service.mediaProcessName)
  }

  function collectSignals() {
    var now = new Date()
    var probeOn = setting("detectProcesses", true) === true
    var data = service.probeData || {}
    return {
      processes: probeOn ? discountOwnMedia(data.processes || []) : [],
      ports: probeOn ? (data.ports || []) : [],
      games: probeOn ? (data.games || []) : [],
      projects: setting("detectProjects", true) === true ? (data.projects || []) : [],
      windows: windowSignals(),
      audio: {
        micActive: service.micActive,
        playbackActive: service.playbackActive,
        cameraActive: setting("detectAudio", true) === true && data.camera === true
      },
      devices: probeOn ? (data.devices || {}) : {},
      time: setting("detectTime", true) === true
        ? { minutes: now.getHours() * 60 + now.getMinutes(), weekday: now.getDay() }
        : {}
    }
  }

  function fingerprintOf(signals) {
    var names = []
    for (var i = 0; i < signals.processes.length; i++) names.push(signals.processes[i].name)
    var apps = []
    for (var w = 0; w < signals.windows.length; w++) apps.push(signals.windows[w].appId)
    return names.sort().join(",") + "|" + apps.sort().join(",") + "|"
      + signals.ports.join(",") + "|" + (signals.audio.micActive ? "m" : "")
      + (signals.audio.playbackActive ? "p" : "") + "|" + signals.games.join(",")
  }

  function runTick() {
    if (!engine || !service.ready) return
    var signals = collectSignals()
    var fingerprint = fingerprintOf(signals)
    var events = engine.tick(signals, Date.now())
    handleEvents(events)
    publish()

    // Back off while nothing is moving; a change resets the cadence.
    if (fingerprint === service.lastFingerprint && events.length === 0) {
      service.idleStreak = Math.min(service.idleStreak + 1, 4)
    } else {
      service.idleStreak = 0
      service.lastFingerprint = fingerprint
    }
    pollTimer.interval = service.baseIntervalMs * Math.pow(2, service.idleStreak)
  }

  function publish() {
    if (!engine) return
    service.snapshot = engine.snapshot()
    service.detectionUpdated()
  }

  // ------------------------------------------------------------------ events

  function handleEvents(events) {
    for (var i = 0; i < events.length; i++) {
      var event = events[i]
      if (event.type === "activated") {
        recordHistory(event.id, event.confidence, event.manual)
        runActions(event.context, "enter")
        if (setting("notifications", true) === true && event.previous !== event.id)
          notify(event.context)
        persistState()
      } else if (event.type === "deactivated") {
        var previous = engine.contextById(event.id)
        if (previous) runActions(previous, "exit")
        persistState()
      } else if (event.type === "learning" || event.type === "locked" || event.type === "unlocked") {
        persistState()
      }
    }
  }

  function notify(context) {
    if (!context) return
    notifier.command = [
      "notify-send", "--app-name=Omarchy Context", "--expire-time=3500",
      (context.icon || "") + "  " + context.name,
      "Context active"
    ]
    notifier.running = true
  }

  Process { id: notifier }

  // ----------------------------------------------------------------- actions
  //
  // Actions are an allowlist, and a short one. There is no "run this command"
  // action and no path by which a context file can execute a shell string: a
  // context that names an unknown action is ignored, and every action that
  // touches the desktop is additionally gated on its automation toggle, all of
  // which are off by default.

  readonly property var allowedActions: ["workspace", "notifications", "launch", "openUrl",
                                         "volume", "media", "stopMedia", "indicator"]

  function runActions(context, phase) {
    if (!context || !Array.isArray(context.actions)) return
    var automation = engine.settings.automation
    for (var i = 0; i < context.actions.length; i++) {
      var action = context.actions[i]
      if (!action || allowedActions.indexOf(String(action.type)) === -1) continue
      if (String(action.when || "enter") !== phase) continue

      switch (String(action.type)) {
        case "workspace":
          if (automation.workspaces !== true) break
          var workspace = String(action.value || "")
          if (/^[A-Za-z0-9_:-]{1,32}$/.test(workspace)) Hyprland.dispatch("workspace " + workspace)
          break
        case "notifications":
          if (automation.notifications !== true) break
          setDoNotDisturb(String(action.value || "") === "dnd")
          break
        case "launch":
          if (automation.launchApps !== true) break
          launchDesktopEntry(String(action.value || ""))
          break
        case "openUrl":
          if (automation.launchApps !== true) break
          openUrl(String(action.value || ""))
          break
        case "volume":
          if (automation.audio !== true) break
          setVolume(Number(action.value))
          break
        case "media":
          if (automation.media !== true) break
          // Passed through unstringified: `value` may be a list of sources, and
          // String() on an array would join them into one nonsense URL.
          playMedia(action.value, action.volume)
          break
        case "stopMedia":
          if (automation.media !== true) break
          stopMedia()
          break
        case "indicator":
          break // the indicator is always live; the action is a no-op marker
      }
    }
  }

  // ------------------------------------------------------------------- media
  //
  // One player, one stream. mpv is used rather than a browser tab because it
  // costs almost nothing, needs no window, and -- with mpv-mpris present --
  // publishes over MPRIS, so what the context started shows up in Omarchy's own
  // media widget and answers the media keys like any other player. The user
  // stays in charge of it by every means they already have.

  property string mediaSource: ""
  property var mediaSources: []
  property int mediaIndex: 0
  property double mediaStartedAt: 0
  property real mediaVolume: -1
  property bool mediaStopping: false
  property string mediaProcessName: ""
  readonly property bool mediaPlaying: mediaPlayer.running
  readonly property string mediaLabel: Media.mediaLabelFor(mediaSource, service.home)
  // The source as mpv actually received it, with "~" expanded. The music bar
  // needs this to recognise its own player: a local source comes back over
  // MPRIS as a file:// url, never in the "~/Music/lofi" form stored here.
  readonly property string mediaSourcePath: Media.mediaExpandHome(mediaSource, service.home)

  // Whether mpv has a list it can move through, or one endless track. The
  // music bar reads this to decide what its skip button should mean.
  readonly property bool mediaIsPlaylist: Media.mediaSourceIsPlaylist(mediaSource, service.home)

  // Invalidates a queued restart whose decision has since been overtaken.
  property int mediaGeneration: 0

  // A stream that dies in the first few seconds never played; one that ends
  // after an hour is a broadcast that finished. Only the first is worth
  // failing over from.
  readonly property int mediaFailureWindowMs: 20000

  Process {
    id: mediaPlayer
    onExited: function (exitCode) {
      if (service.mediaStopping) {
        service.mediaStopping = false
        return
      }
      // Both halves are required, and the `&&` is the whole point. mpv exits 0
      // when it is asked to stop and non-zero when it could not play something,
      // so a clean exit is the user: the media keys, Omarchy's own media
      // widget, `q` in a terminal. Treating that as a dead stream -- which an
      // `||` here did -- meant stopping the music ten seconds in made the
      // engine "fail over" and start the next source, so the thing the user
      // had just switched off came straight back.
      var ranFor = Date.now() - service.mediaStartedAt
      var failedEarly = exitCode !== 0 && ranFor < service.mediaFailureWindowMs
      console.log("omarchy-context: media source ended", JSON.stringify({
        source: service.mediaSource, exitCode: exitCode, ranForMs: ranFor,
        failedEarly: failedEarly, index: service.mediaIndex,
        of: service.mediaSources.length
      }))

      // Live streams rot: a URL that worked last month returns "this live
      // stream is not available" today. Rather than leave the user in silence
      // wondering, walk down the list they configured.
      if (failedEarly && service.mediaIndex + 1 < service.mediaSources.length) {
        service.mediaIndex += 1
        service.startMediaSource()
        return
      }

      var exhausted = failedEarly
      service.mediaSource = ""
      service.publish()
      if (exhausted) service.reportMediaFailure()
    }
  }

  // Silence is an ambiguous failure mode -- the user cannot tell "the action is
  // off" from "the stream is dead". Say so once, and only once per attempt.
  function reportMediaFailure() {
    if (setting("notifications", true) !== true) return
    mediaNotifier.command = [
      "notify-send", "--app-name=Omarchy Context", "--expire-time=6000",
      "♪  Could not play this context's music",
      "Every configured source failed. Check the sources in contexts.json."
    ]
    mediaNotifier.running = true
  }

  Process { id: mediaNotifier }

  // `value` may be one source or a list of them, tried in order.
  function playMedia(source, volume) {
    var sources = Array.isArray(source) ? source.slice(0) : [source]
    var playable = []
    for (var i = 0; i < sources.length; i++) {
      if (Media.mediaCommandFor(sources[i], service.home, volume)) playable.push(String(sources[i]))
      else console.warn("omarchy-context: refusing unplayable media source:", sources[i])
    }
    if (playable.length === 0) return false

    // Re-entering a context whose music is already playing must not restart the
    // track. Nothing is more obviously broken than a song starting over every
    // time the desktop re-detects what you were already doing.
    //
    // The new list is adopted either way, which is the part that used to be
    // skipped: returning before these lines left a fresh context holding the
    // previous one's failover chain. Switch from a context playing [a, b] to
    // one configured with only [a] and the music was right, but the moment `a`
    // died the engine fell through to `b` -- a source the new context never
    // named. The index is re-pointed at whatever is actually playing so the
    // chain carries on from the right rung.
    var keepPlaying = mediaPlayer.running && playable.indexOf(service.mediaSource) !== -1
    service.mediaGeneration += 1
    service.mediaSources = playable
    // Applies to the next source rather than the current one; mpv's volume is
    // set on its command line, and the running player is not restarted here.
    service.mediaVolume = (volume === undefined || volume === null) ? -1 : Number(volume)
    if (keepPlaying) {
      service.mediaIndex = playable.indexOf(service.mediaSource)
      return true
    }
    service.mediaIndex = 0
    return startMediaSource()
  }

  function startMediaSource() {
    var source = service.mediaSources[service.mediaIndex]
    var volume = service.mediaVolume < 0 ? undefined : service.mediaVolume
    var command = Media.mediaCommandFor(source, service.home, volume)
    if (!command) return false
    service.mediaProcessName = String(command[0])

    if (mediaPlayer.running) {
      service.mediaStopping = true
      mediaPlayer.running = false
    }
    service.mediaSource = source
    service.mediaStartedAt = Date.now()
    mediaPlayer.command = command
    mediaPlayer.running = true
    service.publish()
    return true
  }

  // Skipping by hand. The failover path above only ever runs with a player that
  // has already exited, so this is the one caller that has to take a live one
  // down itself -- and it starts the next source a turn of the event loop
  // later, rather than asking one Process to stop and start in the same turn
  // and race its own exit signal. The exit that follows is the old player's,
  // and `mediaStopping` is what keeps it from being read as a dead stream.
  function nextMediaSource() {
    if (service.mediaSources.length < 2) return false
    service.mediaIndex = (service.mediaIndex + 1) % service.mediaSources.length
    if (!mediaPlayer.running) return startMediaSource()

    service.mediaStopping = true
    mediaPlayer.running = false
    service.mediaGeneration += 1
    var generation = service.mediaGeneration
    Qt.callLater(function () {
      // A context change or a stop landing between the kill and this callback
      // has already decided what should be playing. Restarting from the index
      // this skip picked would then be an audible rewind of something else.
      if (generation !== service.mediaGeneration) return
      service.startMediaSource()
    })
    return true
  }

  function stopMedia() {
    service.mediaSources = []
    service.mediaIndex = 0
    service.mediaGeneration += 1
    if (mediaPlayer.running) {
      service.mediaStopping = true
      mediaPlayer.running = false
    }
    service.mediaSource = ""
    service.publish()
  }

  function setDoNotDisturb(enabled) {
    var notifications = shell && typeof shell.firstPartyServiceFor === "function"
      ? shell.firstPartyServiceFor("omarchy.notifications") : null
    if (notifications && typeof notifications.setDoNotDisturb === "function")
      notifications.setDoNotDisturb(enabled === true)
  }

  // A launch action names a desktop entry, never a command line. Resolving it
  // through the shell's app library means the plugin can only ever start
  // something the user already has installed as an application.
  function launchDesktopEntry(entryId) {
    if (!entryId || !/^[A-Za-z0-9._-]{1,128}$/.test(entryId)) return
    Quickshell.execDetached(["gtk-launch", entryId])
  }

  function openUrl(url) {
    if (!/^https?:\/\/[A-Za-z0-9._~:\/?#\[\]@!$&'()*+,;=%-]{1,512}$/.test(url)) return
    Quickshell.execDetached(["xdg-open", url])
  }

  function setVolume(percent) {
    var value = Math.max(0, Math.min(100, Math.round(Number(percent))))
    if (!isFinite(value)) return
    Quickshell.execDetached(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", (value / 100).toFixed(2)])
  }

  // --------------------------------------------------------------- commands
  //
  // Every mutation funnels through here so the CLI, the panel, and the
  // switcher cannot drift apart.

  function activateContext(id, options) {
    var result = engine.activate(id, Date.now(), options || { manual: true })
    if (result.ok) { handleEvents(result.events); publish() }
    return result
  }

  function deactivateContext() {
    var result = engine.deactivate(Date.now(), "manual")
    handleEvents(result.events)
    publish()
    return result
  }

  function lockContext(id) {
    var result = engine.lock(id || engine.activeId, Date.now())
    if (result.ok) { handleEvents(result.events); publish() }
    return result
  }

  function unlockContext() {
    var result = engine.unlock()
    handleEvents(result.events)
    publish()
    return result
  }

  function respondToSuggestion(id, answer) {
    var result = engine.respond(id, answer, Date.now())
    handleEvents(result.events)
    publish()
    return result
  }

  function holdFor(id, minutes) {
    var until = Date.now() + Math.max(1, Number(minutes)) * 60000
    return activateContext(id, { manual: true, untilMs: until })
  }

  function resumeAutomatic() {
    engine.unlock()
    engine.activeManual = false
    publish()
    scheduleTick()
  }

  // Turn what is running right now into a new custom context. This is the
  // no-source-editing path: the engine already knows which signals fired, so
  // the new context is seeded from them rather than typed out by hand.
  function createContextFromCurrent(name, icon) {
    var signals = collectSignals()
    var processes = candidateProcesses(signals)
    var apps = []
    for (var w = 0; w < signals.windows.length && apps.length < 4; w++) {
      var appId = signals.windows[w].appId
      if (appId && apps.indexOf(appId) === -1) apps.push(appId)
    }

    var id = String(name || "custom").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "")
    if (!id) id = "custom-" + Date.now()
    if (engine.contextById(id)) id = id + "-" + Date.now()

    var built = {
      id: id,
      name: String(name || "Custom context"),
      icon: String(icon || "✦"),
      label: String(name || "CUSTOM").toUpperCase().slice(0, 10),
      priority: 65,
      enabled: true,
      saturation: 100,
      signals: [],
      rules: [],
      actions: []
    }
    if (apps.length > 0) built.signals.push({ type: "app", any: apps, score: 35, label: "Windows open" })
    if (processes.length > 0) built.signals.push({ type: "process", any: processes, score: 35, label: "Tools running" })
    if (signals.projects.length > 0)
      built.signals.push({ type: "path", any: [signals.projects[0].path], score: 40, label: signals.projects[0].name })
    if (signals.ports.length > 0) {
      var devPorts = signals.ports.filter(function (port) { return port >= 3000 && port <= 9999 })
      if (devPorts.length > 0) built.signals.push({ type: "port", any: devPorts, score: 20, label: "Local server" })
    }
    if (built.signals.length === 0) return { ok: false, error: "nothing detectable is running" }

    var next = service.customContexts.slice(0)
    next.push(built)
    service.customContexts = next
    engine.setContexts(next)
    persistContexts()
    publish()
    return { ok: true, id: id }
  }

  // Session plumbing that can share a name with something user-facing, or that
  // a context happens to mention. Excluded outright.
  readonly property var boringProcesses: [
    "Hyprland", "Xwayland", "quickshell", "qs", "systemd", "(sd-pam)", "dbus-broker",
    "dbus-broker-launch", "dbus-monitor", "pipewire", "pipewire-pulse", "wireplumber",
    "gnome-keyring-daemon", "polkitd", "udisksd", "at-spi-bus-launcher",
    "at-spi2-registryd", "dconf-service", "xdg-desktop-portal", "xdg-document-portal",
    "xdg-permission-store", "gvfsd", "hypridle", "hyprsunset", "hyprpaper", "fcitx5",
    "bt-agent", "chrome_crashpad_handler", "bash", "zsh", "sh", "fish", "sleep"
  ]

  // Which of the running processes describe what the user is *doing*?
  //
  // Only two things count as evidence: the process owns a window, or some
  // context already names it as a tool worth noticing. Everything else on a
  // desktop is session plumbing -- keyring daemons, dbus helpers, crash
  // handlers -- and a generated context seeded with those would fire whenever
  // the user was merely logged in, which is the opposite of a context.
  function candidateProcesses(signals) {
    var known = ({})
    for (var c = 0; c < service.customContexts.length; c++) {
      var list = service.customContexts[c].signals || []
      for (var s = 0; s < list.length; s++) {
        if (String(list[s].type) !== "process") continue
        var names = list[s].any || []
        for (var n = 0; n < names.length; n++) known[String(names[n]).toLowerCase()] = true
      }
    }

    var windowed = ({})
    for (var w = 0; w < signals.windows.length; w++) {
      var appId = String(signals.windows[w].appId || "").toLowerCase()
      if (appId) windowed[appId] = true
    }

    var out = []
    for (var i = 0; i < signals.processes.length && out.length < 6; i++) {
      var candidate = String(signals.processes[i].name || "")
      var lowered = candidate.toLowerCase()
      if (!candidate || candidate.length > 40) continue
      if (boringProcesses.indexOf(candidate) !== -1) continue
      if (!windowed[lowered] && !known[lowered]) continue
      if (out.indexOf(candidate) === -1) out.push(candidate)
    }
    return out
  }

  // --------------------------------------------------------------------- IPC

  IpcHandler {
    target: "omarchy-context"

    function status(): string { return JSON.stringify(service.statusPayload()) }
    function contexts(): string { return JSON.stringify(service.contextsPayload()) }
    function history(): string { return JSON.stringify({ entries: service.history }) }

    function activate(id: string): string {
      var result = service.activateContext(id, { manual: true })
      return result.ok ? "ok" : ("error: " + result.error)
    }
    function deactivate(): string { service.deactivateContext(); return "ok" }
    function automatic(): string { service.resumeAutomatic(); return "ok" }
    function lock(id: string): string {
      var result = service.lockContext(id)
      return result.ok ? "ok" : ("error: " + result.error)
    }
    function unlock(): string { service.unlockContext(); return "ok" }
    function hold(id: string, minutes: string): string {
      var result = service.holdFor(id, parseInt(minutes, 10) || 60)
      return result.ok ? "ok" : ("error: " + result.error)
    }
    function respond(id: string, answer: string): string {
      service.respondToSuggestion(id, answer)
      return "ok"
    }
    function stopMusic(): string { service.stopMedia(); return "ok" }
    function nextMusic(): string { return service.nextMediaSource() ? "ok" : "nothing to skip to" }
    function refresh(): string { service.scheduleTick(); return "ok" }
    function reload(): string { contextsFile.reload(); return "ok" }
    function clearHistory(): string { service.clearHistory(); return "ok" }
    function resetLearning(): string {
      service.engine.resetLearning(); service.persistState(); service.publish(); return "ok"
    }
    function create(name: string, icon: string): string {
      var result = service.createContextFromCurrent(name, icon)
      return result.ok ? ("ok: " + result.id) : ("error: " + result.error)
    }
    function panel(): string { service.panelRequested(); return "ok" }
    function switcher(): string { service.switcherRequested(); return "ok" }
  }

  function labelsOf(matched) {
    return (matched || []).map(function (hit) { return hit.label })
  }

  function statusPayload() {
    var snap = service.snapshot
    // `matched` is flattened to labels on the way out so every consumer of the
    // IPC surface sees one shape, whether it reads `active` or `results`.
    var active = snap.active ? {
      id: snap.active.id, name: snap.active.name, icon: snap.active.icon,
      label: snap.active.label, confidence: snap.active.confidence,
      matched: labelsOf(snap.active.matched), since: snap.active.since,
      manual: snap.active.manual, untilMs: snap.active.untilMs
    } : null
    return {
      state: snap.state,
      enabled: snap.enabled,
      active: active,
      locked: snap.locked,
      suggestion: snap.suggestion ? { id: snap.suggestion.id, confidence: snap.suggestion.confidence } : null,
      results: snap.results.map(function (entry) {
        return {
          id: entry.id, name: entry.name, icon: entry.icon,
          confidence: entry.confidence,
          matched: service.labelsOf(entry.matched)
        }
      }),
      automation: snap.automation,
      media: service.mediaPlaying
        ? { playing: true, source: Media.mediaLabelFor(service.mediaSource, service.home) }
        : { playing: false, source: "" },
      probe: {
        processes: (service.probeData.processes || []).length,
        windows: service.toplevels.length,
        projects: (service.probeData.projects || []).length,
        mic: service.micActive,
        playback: service.playbackActive
      },
      error: service.lastError
    }
  }

  function contextsPayload() {
    var list = []
    for (var i = 0; i < service.customContexts.length; i++) {
      var context = service.customContexts[i]
      var scored = Scoring.resultFor(service.snapshot.results, context.id)
      list.push({
        id: context.id, name: context.name, icon: context.icon,
        priority: context.priority, enabled: context.enabled !== false,
        confidence: scored ? scored.confidence : 0,
        automatic: service.engine ? service.engine.isAutomatic(context.id) : false,
        custom: !isBuiltin(context.id)
      })
    }
    return { contexts: list, path: service.contextsPath }
  }

  function isBuiltin(id) {
    var builtins = Contexts.builtinContexts()
    for (var i = 0; i < builtins.length; i++) if (builtins[i].id === id) return true
    return false
  }

  // Keep the engine honest when the compositor or audio graph changes without
  // the poll timer having fired.
  Connections {
    target: ToplevelManager
    function onActiveToplevelChanged() { if (service.ready) service.scheduleTick() }
  }
}
