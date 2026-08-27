// Specs for the Context Engine, straight from the behaviour the plugin
// promises: what each context detects, how priority resolves a tie, how the
// state machine moves, and what it refuses to do.

const {
  api, HOME, signals, newEngine, score, confidenceOf,
  describe, it, assert, assertEqual, assertAbove, assertBelow, run
} = require("./harness");

const ACTIVATE = 70;

function top(results) {
  const best = api.bestCandidate(results, { activate: ACTIVATE, priorityWeight: 0.5 });
  return best ? best.id : null;
}

// ---------------------------------------------------------------- detection

describe("Detection", () => {
  it("Claude Code in a git project is Development", () => {
    const results = score(signals({
      processes: ["claude", "foot"],
      windows: ["foot"],
      projects: [{ path: HOME + "/Projects/app", markers: ["git"], isGit: true }]
    }));
    assertEqual(top(results), "development");
  });

  it("Codex counts as much as Claude Code", () => {
    const withClaude = confidenceOf(score(signals({ processes: ["claude"] })), "development");
    const withCodex = confidenceOf(score(signals({ processes: ["codex"] })), "development");
    assertEqual(withCodex, withClaude);
  });

  it("VS Code on its own is not confident enough to activate", () => {
    const results = score(signals({ processes: ["code"], windows: ["code"] }));
    assertBelow(confidenceOf(results, "development"), ACTIVATE, "VS Code alone");
    assertEqual(top(results), null);
  });

  it("Steam plus a game is Gaming", () => {
    const results = score(signals({ processes: ["steam"], games: ["eldenring.exe"] }));
    assertEqual(top(results), "gaming");
  });

  it("Blender is Creative", () => {
    const results = score(signals({ processes: ["blender"], windows: ["blender"] }));
    assertEqual(top(results), "creative");
  });

  it("OBS with a live microphone is Streaming", () => {
    const results = score(signals({
      processes: ["obs"],
      audio: { micActive: true, playbackActive: false, cameraActive: false }
    }));
    assertEqual(top(results), "streaming");
  });

  it("Zoom with a live microphone is Meeting", () => {
    const results = score(signals({
      processes: ["zoom"],
      audio: { micActive: true, playbackActive: false, cameraActive: false }
    }));
    assertEqual(top(results), "meeting");
  });

  it("a Google Meet tab with a live microphone is Meeting", () => {
    const results = score(signals({
      windows: [{ appId: "chromium", title: "Standup — meet.google.com" }],
      audio: { micActive: true, playbackActive: false, cameraActive: false }
    }));
    assertEqual(top(results), "meeting");
  });

  it("Spotify alone is Media", () => {
    const results = score(signals({
      processes: ["spotify"],
      audio: { micActive: false, playbackActive: true, cameraActive: false }
    }));
    assertEqual(top(results), "media");
  });

  it("a localhost dev server contributes to Development", () => {
    const without = confidenceOf(score(signals({ processes: ["claude"] })), "development");
    const withPort = confidenceOf(score(signals({ processes: ["claude"], ports: [3000] })), "development");
    assertAbove(withPort, without, "listening on :3000");
  });

  it("an unrelated listening port does not", () => {
    const without = confidenceOf(score(signals({ processes: ["claude"] })), "development");
    const withPort = confidenceOf(score(signals({ processes: ["claude"], ports: [631] })), "development");
    assertEqual(withPort, without);
  });

  it("nothing running detects nothing", () => {
    const results = score(signals({}));
    assertEqual(top(results), null);
    assertEqual(results[0].confidence, 0);
  });
});

// ----------------------------------------------------------------- priority

describe("Priority", () => {
  it("Steam plus Spotify is Gaming, not Media", () => {
    const results = score(signals({
      processes: ["steam", "spotify"],
      games: ["game.exe"],
      audio: { micActive: false, playbackActive: true, cameraActive: false }
    }));
    assertAbove(confidenceOf(results, "media"), 0, "Media should still score");
    assertEqual(top(results), "gaming");
  });

  it("OBS plus a game is Streaming, not Gaming", () => {
    const results = score(signals({
      processes: ["obs", "steam"],
      games: ["game.exe"],
      audio: { micActive: true, playbackActive: false, cameraActive: false }
    }));
    assertAbove(confidenceOf(results, "gaming"), ACTIVATE, "Gaming should still be confident");
    assertEqual(top(results), "streaming");
  });

  it("Claude Code plus VS Code is Development, not Research", () => {
    const results = score(signals({
      processes: ["claude", "code", "foot"],
      windows: ["code", "firefox", "foot"],
      projects: [{ path: HOME + "/Projects/app", markers: ["git"], isGit: true }]
    }));
    assertEqual(top(results), "development");
  });

  it("music playing while developing does not steal the desktop", () => {
    const engine = newEngine();
    const working = signals({
      processes: ["claude", "code", "foot"],
      windows: ["code", "foot"],
      projects: [{ path: HOME + "/Projects/app", markers: ["git"], isGit: true }]
    });
    engine.tick(working, 1000);
    engine.tick(working, 20000);
    engine.respond("development", "switch", 21000);
    assertEqual(engine.activeId, "development");

    const withMusic = signals({
      processes: ["claude", "code", "foot", "spotify"],
      windows: ["code", "foot"],
      projects: [{ path: HOME + "/Projects/app", markers: ["git"], isGit: true }],
      audio: { micActive: false, playbackActive: true, cameraActive: false }
    });
    for (let t = 30000; t <= 300000; t += 10000) engine.tick(withMusic, t);
    assertEqual(engine.activeId, "development", "Spotify must not displace Development");
  });
});

// -------------------------------------------------------------------- state

describe("State machine", () => {
  const working = signals({
    processes: ["claude", "code", "foot"],
    windows: ["code", "foot"],
    projects: [{ path: HOME + "/Projects/app", markers: ["git"], isGit: true }]
  });

  it("no signals means IDLE", () => {
    const engine = newEngine();
    engine.tick(signals({}), 1000);
    assertEqual(engine.state, "IDLE");
  });

  it("a weak signal means DETECTING", () => {
    const engine = newEngine();
    engine.tick(signals({ processes: ["code"], windows: ["code"] }), 1000);
    assertEqual(engine.state, "DETECTING");
  });

  it("a confident signal that holds means SUGGESTED", () => {
    const engine = newEngine();
    engine.tick(working, 1000);
    assertEqual(engine.state, "DETECTING", "not before the debounce elapses");
    engine.tick(working, 20000);
    assertEqual(engine.state, "SUGGESTED");
    assertEqual(engine.suggestion.id, "development");
  });

  it("accepting a suggestion means ACTIVE", () => {
    const engine = newEngine();
    engine.tick(working, 1000);
    engine.tick(working, 20000);
    engine.respond("development", "switch", 21000);
    assertEqual(engine.state, "ACTIVE");
    assertEqual(engine.activeId, "development");
    assertEqual(engine.suggestion, null);
  });

  it("losing the signals means EXITING, then IDLE after the grace period", () => {
    const engine = newEngine();
    engine.tick(working, 1000);
    engine.tick(working, 20000);
    engine.respond("development", "switch", 21000);

    engine.tick(signals({}), 25000);
    assertEqual(engine.state, "EXITING");
    assertEqual(engine.activeId, "development", "still active during the grace period");

    engine.tick(signals({}), 70000);
    assertEqual(engine.state, "IDLE");
    assertEqual(engine.activeId, "");
  });

  it("a momentary dip does not end the context", () => {
    const engine = newEngine();
    engine.tick(working, 1000);
    engine.tick(working, 20000);
    engine.respond("development", "switch", 21000);
    engine.tick(signals({}), 25000);
    engine.tick(working, 30000);
    assertEqual(engine.state, "ACTIVE");
    assertEqual(engine.activeId, "development");
  });

  it("ignoring a suggestion silences that context for a while", () => {
    const engine = newEngine();
    engine.tick(working, 1000);
    engine.tick(working, 20000);
    engine.respond("development", "ignore", 21000);
    assertEqual(engine.suggestion, null);
    engine.tick(working, 40000);
    engine.tick(working, 100000);
    assertEqual(engine.suggestion, null, "still snoozed");
    engine.tick(working, 21000 + 900000 + 60000);
    assert(engine.suggestion !== null, "the suggestion returns once the snooze expires");
  });

  it("'Always' switches now and automatically next time", () => {
    const engine = newEngine();
    engine.tick(working, 1000);
    engine.tick(working, 20000);
    engine.respond("development", "always", 21000);
    assertEqual(engine.activeId, "development");
    assert(engine.isAutomatic("development"), "development is now automatic");

    engine.deactivate(30000, "manual");
    engine.tick(working, 100000);
    engine.tick(working, 130000);
    assertEqual(engine.activeId, "development", "activates without asking");
    assertEqual(engine.suggestion, null, "and without a suggestion card");
  });

  it("three accepted suggestions offer to automate the context", () => {
    const engine = newEngine();
    let offered = false;
    for (let round = 0; round < 3; round++) {
      const events = engine.respond("development", "switch", 1000 * (round + 1)).events;
      if (events.some((event) => event.type === "offer-automatic")) offered = true;
    }
    assert(offered, "an offer-automatic event is emitted");
    assertEqual(engine.learningFor("development").accepted, 3);
  });

  it("resetting learning forgets everything", () => {
    const engine = newEngine();
    engine.respond("development", "always", 1000);
    assert(engine.isAutomatic("development"));
    engine.resetLearning();
    assert(!engine.isAutomatic("development"));
  });
});

// --------------------------------------------------------- lock and hold

describe("Locked and temporary contexts", () => {
  const gaming = signals({ processes: ["steam"], games: ["game.exe"] });

  it("a locked context cannot be replaced by detection", () => {
    const engine = newEngine();
    engine.lock("gaming", 1000);
    assertEqual(engine.activeId, "gaming");

    const working = signals({
      processes: ["claude", "code", "foot"],
      windows: ["code", "foot"],
      projects: [{ path: HOME + "/Projects/app", markers: ["git"], isGit: true }]
    });
    for (let t = 10000; t <= 200000; t += 10000) engine.tick(working, t);
    assertEqual(engine.activeId, "gaming", "still locked to Gaming");
    assertEqual(engine.suggestion, null);
  });

  it("a locked context refuses a manual switch until it is unlocked", () => {
    const engine = newEngine();
    engine.lock("gaming", 1000);
    const refused = engine.activate("development", 2000, { manual: true });
    assert(!refused.ok, "activation is refused while locked");
    engine.unlock();
    const allowed = engine.activate("development", 3000, { manual: true });
    assert(allowed.ok, "and allowed once unlocked");
  });

  it("a temporary context releases itself when its time is up", () => {
    const engine = newEngine();
    engine.activate("gaming", 1000, { manual: true, untilMs: 1000 + 2 * 3600 * 1000 });
    engine.tick(gaming, 60000);
    assertEqual(engine.activeId, "gaming");
    engine.tick(signals({}), 1000 + 2 * 3600 * 1000 + 1);
    assertEqual(engine.activeId, "", "released when the hold expires");
  });
});

// ----------------------------------------------------------- custom contexts

describe("Custom contexts", () => {
  const lifeOS = {
    id: "lifeos",
    name: "LifeOS",
    icon: "💻",
    label: "LIFEOS",
    priority: 75,
    enabled: true,
    saturation: 100,
    // Weighted the way a context that is *about a project* has to be: the
    // generic tooling signals cannot reach the threshold between them, so the
    // directory is what decides.
    signals: [
      { type: "process", any: ["claude"], score: 25, label: "Claude Code" },
      { type: "app", any: ["code"], score: 15, label: "VS Code" },
      { type: "path", any: ["~/Projects/LifeOS"], score: 35, label: "LifeOS project" },
      { type: "port", any: [3000], score: 15, label: "localhost:3000" }
    ],
    rules: [
      { label: "Agent inside LifeOS", all: ["process:claude", "path:~/Projects/LifeOS"], score: 20 }
    ],
    actions: []
  };

  function withCustom(snapshot) {
    return api.scoreAll(api.builtinContexts().concat([lifeOS]), snapshot, { home: HOME });
  }

  it("a user-defined context outranks the built-in it overlaps with", () => {
    const results = withCustom(signals({
      processes: ["claude", "code"],
      windows: ["code"],
      ports: [3000],
      projects: [{ path: HOME + "/Projects/LifeOS", markers: ["git", "package.json"], isGit: true }]
    }));
    assertEqual(api.bestCandidate(results, { activate: ACTIVATE, priorityWeight: 0.5 }).id, "lifeos");
  });

  it("its directory trigger is what distinguishes it", () => {
    const elsewhere = withCustom(signals({
      processes: ["claude", "code"],
      windows: ["code"],
      ports: [3000],
      projects: [{ path: HOME + "/Projects/Other", markers: ["git"], isGit: true }]
    }));
    assertBelow(confidenceOf(elsewhere, "lifeos"), ACTIVATE, "a different project must not trigger LifeOS");
  });

  it("a path trigger matches subdirectories of the project", () => {
    const nested = withCustom(signals({
      processes: ["claude"],
      projects: [{ path: HOME + "/Projects/LifeOS/apps/web", markers: ["package.json"] }]
    }));
    assertAbove(confidenceOf(nested, "lifeos"), 0);
  });

  it("a disabled context is never scored", () => {
    const disabled = Object.assign({}, lifeOS, { enabled: false });
    const results = api.scoreAll(api.builtinContexts().concat([disabled]), signals({
      processes: ["claude"], ports: [3000]
    }), { home: HOME });
    assertEqual(api.resultFor(results, "lifeos"), null);
  });
});

// -------------------------------------------------------------- rule engine

describe("Rule engine", () => {
  it("a rule fires only when every condition in `all` holds", () => {
    const context = {
      id: "test", name: "Test", icon: "T", priority: 50, enabled: true, saturation: 100,
      signals: [], rules: [{ label: "OBS and mic", all: ["process:obs", "audio:mic"], score: 100 }]
    };
    const both = api.scoreContext(context, signals({
      processes: ["obs"], audio: { micActive: true }
    }), { home: HOME });
    assertEqual(both.confidence, 100);

    const partial = api.scoreContext(context, signals({ processes: ["obs"] }), { home: HOME });
    assertEqual(partial.confidence, 0);
  });

  it("`any` needs one of its conditions, `all` needs all of them", () => {
    const context = {
      id: "test", name: "Test", icon: "T", priority: 50, enabled: true, saturation: 100,
      signals: [],
      rules: [{
        label: "A launcher with a game",
        any: ["process:steam", "process:lutris"],
        all: ["game:any"],
        score: 100
      }]
    };
    assertEqual(api.scoreContext(context, signals({ processes: ["lutris"], games: ["g"] }), { home: HOME }).confidence, 100);
    assertEqual(api.scoreContext(context, signals({ processes: ["lutris"] }), { home: HOME }).confidence, 0);
    assertEqual(api.scoreContext(context, signals({ games: ["g"] }), { home: HOME }).confidence, 0);
  });

  it("an unknown condition never fires a rule", () => {
    const context = {
      id: "test", name: "Test", icon: "T", priority: 50, enabled: true, saturation: 100,
      signals: [], rules: [{ label: "Nonsense", all: ["telepathy:on"], score: 100 }]
    };
    assertEqual(api.scoreContext(context, signals({}), { home: HOME }).confidence, 0);
  });
});

// ------------------------------------------------------------------ signals

describe("Signal matching", () => {
  it("a process name matches exactly, not as a substring", () => {
    const results = score(signals({ processes: ["nodemon-supervisor"] }));
    assertEqual(confidenceOf(results, "development"), 0, "'node' must not match 'nodemon-supervisor'");
  });

  it("time is one input among many, never the whole story", () => {
    const workHours = api.scoreAll(
      api.builtinContexts().map((c) => (c.id === "work" ? Object.assign({}, c, { enabled: true }) : c)),
      signals({ time: { minutes: 10 * 60 } }),
      { home: HOME }
    );
    assertBelow(confidenceOf(workHours, "work"), ACTIVATE, "the clock alone cannot activate Work");
  });

  it("a wrapped time window still matches across midnight", () => {
    const context = {
      id: "night", name: "Night", icon: "N", priority: 50, enabled: true, saturation: 100,
      signals: [{ type: "time", from: "22:00", to: "02:00", score: 100, label: "Late" }], rules: []
    };
    assertEqual(api.scoreContext(context, signals({ time: { minutes: 23 * 60 } }), {}).confidence, 100);
    assertEqual(api.scoreContext(context, signals({ time: { minutes: 1 * 60 } }), {}).confidence, 100);
    assertEqual(api.scoreContext(context, signals({ time: { minutes: 12 * 60 } }), {}).confidence, 0);
  });

  it("every match is explained by a label the panel can show", () => {
    const results = score(signals({ processes: ["claude", "code"], windows: ["code"] }));
    const development = api.resultFor(results, "development");
    assert(development.matched.length > 0);
    for (const hit of development.matched) {
      assert(typeof hit.label === "string" && hit.label.length > 0, "each match carries a label");
      assert(typeof hit.score === "number", "and the points it contributed");
    }
  });
});

// ------------------------------------------------------------- persistence

describe("Persistence", () => {
  it("settings survive a round trip through the engine", () => {
    const engine = newEngine();
    engine.setSettings({
      thresholds: { activate: 55, exit: 20 },
      automation: { workspaces: true }
    });
    assertEqual(engine.settings.thresholds.activate, 55);
    assertEqual(engine.settings.thresholds.exit, 20);
    assertEqual(engine.settings.automation.workspaces, true);
    assertEqual(engine.settings.automation.launchApps, false, "unspecified keys keep their defaults");
    assertEqual(engine.settings.suggestions.enabled, true);
  });

  it("learned rules restore from a saved state file", () => {
    const engine = newEngine();
    engine.setLearning({ gaming: { accepted: 4, ignored: 0, auto: true } });
    assert(engine.isAutomatic("gaming"));

    const restored = newEngine();
    restored.setLearning(JSON.parse(JSON.stringify(engine.learning)));
    assert(restored.isAutomatic("gaming"), "the automatic bit survives a save and load");
  });

  it("the snapshot carries everything a view needs", () => {
    const engine = newEngine();
    engine.tick(signals({ processes: ["claude"], ports: [3000] }), 1000);
    const snapshot = engine.snapshot();
    assert("state" in snapshot && "results" in snapshot && "active" in snapshot);
    assert("suggestion" in snapshot && "locked" in snapshot && "automation" in snapshot);
  });
});

// ------------------------------------------------------------------ safety

describe("Safety and privacy", () => {
  it("automation is off in a default configuration", () => {
    const settings = api.engineDefaultSettings();
    assertEqual(settings.automation.workspaces, false);
    assertEqual(settings.automation.launchApps, false);
    assertEqual(settings.automation.closeApps, false);
    assertEqual(settings.automation.audio, false);
    assertEqual(settings.automation.notifications, false);
  });

  it("detection is on and local-only by default", () => {
    const settings = api.engineDefaultSettings();
    assertEqual(settings.enabled, true);
    assertEqual(settings.privacy.localOnly, true);
    assertEqual(settings.ui.indicator, true);
  });

  it("no built-in context ships an action that runs a command", () => {
    const allowed = ["workspace", "notifications", "launch", "openUrl", "volume",
                     "media", "stopMedia", "indicator"];
    for (const context of api.builtinContexts()) {
      for (const action of context.actions || []) {
        assert(allowed.indexOf(action.type) !== -1, `${context.id} declares a disallowed action: ${action.type}`);
      }
    }
  });

  it("the engine performs no I/O of any kind", () => {
    // The engine is handed its signals and its clock; if it tried to reach a
    // file or a socket it would have to do it through a global that a pure
    // function scope does not have. Proving that here is what keeps the
    // "local-first" claim structural rather than aspirational.
    const source = require("fs").readFileSync(
      require("path").join(__dirname, "..", "engine", "Engine.js"), "utf8");
    for (const forbidden of ["require(", "XMLHttpRequest", "fetch(", "WebSocket", "import("]) {
      assert(source.indexOf(forbidden) === -1, `Engine.js must not reference ${forbidden}`);
    }
  });
});

// -------------------------------------------------------------------- media

describe("Media sources", () => {
  const HOME_DIR = "/home/tester";

  function command(source, volume) {
    return api.mediaCommandFor(source, HOME_DIR, volume);
  }

  it("plays an http(s) stream, audio only", () => {
    const argv = command("https://www.youtube.com/watch?v=jfKfPfyJRdk");
    assert(argv !== null, "a youtube url should be playable");
    assertEqual(argv[0], "mpv");
    assert(argv.includes("--no-video"), "video is never requested");
    assert(argv.includes("--ytdl-format=bestaudio/best"), "audio-only format");
    assertEqual(argv[argv.length - 1], "https://www.youtube.com/watch?v=jfKfPfyJRdk");
  });

  it("plays a folder inside the home directory, shuffled", () => {
    const argv = command("~/Music/lofi");
    assert(argv !== null);
    assert(argv.includes("--shuffle"), "a folder is shuffled");
    assertEqual(argv[argv.length - 1], HOME_DIR + "/Music/lofi");
  });

  it("plays a single file without shuffling it", () => {
    const argv = command("~/Music/beats.mp3");
    assert(argv !== null);
    assert(!argv.includes("--shuffle"), "a single file is not a playlist");
  });

  it("clamps a volume and keeps it an option, not a file", () => {
    const loud = command("~/Music/lofi", 900);
    assert(loud.includes("--volume=100"));
    const quiet = command("~/Music/lofi", -5);
    assert(quiet.includes("--volume=0"));
    assertEqual(loud[loud.length - 1], HOME_DIR + "/Music/lofi", "the source stays last");
  });

  it("leaves the volume alone when none is configured", () => {
    const argv = command("~/Music/lofi");
    assert(!argv.some((part) => part.indexOf("--volume") === 0),
      "no volume option means mpv keeps the user's own setting");
  });

  it("plays a path with spaces in it", () => {
    // Most real music folders have one. The result is an argv array, so the
    // space is not a separator and never was.
    const argv = command("~/Music/Lo Fi Beats");
    assert(argv !== null, "a folder name with spaces is playable");
    assertEqual(argv[argv.length - 1], HOME_DIR + "/Music/Lo Fi Beats");
  });

  it("tells a folder named with dots from a climb out of home", () => {
    assert(command("~/Music/Vol..2") !== null, "'..' inside a name is just a name");
    assertEqual(command("~/Music/../../etc"), null, "a real parent hop is refused");
  });

  it("refuses control characters in a path", () => {
    assertEqual(command("~/Music/a\nb"), null);
    assertEqual(command("~/Music/a\u0000b"), null);
  });

  it("refuses anything outside the home directory", () => {
    assertEqual(command("/etc/passwd"), null);
    assertEqual(command("/usr/bin/mpv"), null);
    assertEqual(command("~/../../etc/shadow"), null, "climbing out of home is refused");
    assertEqual(command("~/Music/../../.ssh/id_rsa"), null);
  });

  it("refuses every scheme but http and https", () => {
    for (const source of ["file:///etc/passwd", "ftp://host/x", "javascript:alert(1)",
                          "data:text/plain,x", "//evil.test/x", "evil.test/x"]) {
      assertEqual(command(source), null, `${source} must not be playable`);
    }
  });

  it("refuses a source that tries to be a command", () => {
    for (const source of ["; rm -rf /", "$(id)", "`id`", "x && curl evil.test",
                          "https://ok.test/a b", "--script=/tmp/evil.lua"]) {
      assertEqual(command(source), null, `${source} must not be playable`);
    }
  });

  it("never produces anything but an argv array", () => {
    const argv = command("https://ok.test/stream.mp3", 50);
    assert(Array.isArray(argv), "the result is an array, so there is no shell to inject into");
    for (const part of argv) {
      assertEqual(typeof part, "string");
      assert(part.indexOf("\n") === -1 && part.indexOf(";") === -1 || part.indexOf("http") === 0,
        `argv entry looks unsafe: ${part}`);
    }
  });

  it("does not read its own player back as a signal", () => {
    const processes = [{ name: "code", count: 1 }, { name: "mpv", count: 1 }];
    const discounted = api.mediaDiscountOwnPlayer(processes, "mpv");
    assertEqual(discounted.length, 1, "our own mpv is gone");
    assertEqual(discounted[0].name, "code");

    // And the consequence that actually matters: Media must not light up
    // because a Development context started some music.
    const scored = score(signals({ processes: discounted.map((p) => p.name) }));
    assertEqual(confidenceOf(scored, "media"), 0, "the plugin's own music is not evidence");
  });

  it("still counts a player the user started themselves", () => {
    const processes = [{ name: "mpv", count: 2 }];
    const discounted = api.mediaDiscountOwnPlayer(processes, "mpv");
    assertEqual(discounted.length, 1, "the second mpv survives");
    assertEqual(discounted[0].count, 1);

    const scored = score(signals({ processes: ["mpv"] }));
    assertAbove(confidenceOf(scored, "media"), 0, "a user's own player is evidence");
  });

  it("discounts nothing when no player of ours is running", () => {
    const processes = [{ name: "mpv", count: 1 }, { name: "code", count: 1 }];
    assertEqual(api.mediaDiscountOwnPlayer(processes, "").length, 2);
  });

  it("knows which sources mpv can actually skip within", () => {
    // Each source is its own mpv holding one argument, so only a folder is a
    // list mpv can advance through. A stream is one endless track, and the
    // only meaningful "next" for it is the next configured source.
    assert(api.mediaSourceIsPlaylist("~/Music/lofi", HOME_DIR), "a folder is a playlist");
    assert(!api.mediaSourceIsPlaylist("~/Music/beats.mp3", HOME_DIR), "one file is not");
    assert(!api.mediaSourceIsPlaylist("https://ok.test/stream.mp3", HOME_DIR), "a stream is not");
    assert(!api.mediaSourceIsPlaylist("/etc/passwd", HOME_DIR), "an unplayable source is not");
    assert(!api.mediaSourceIsPlaylist("", HOME_DIR));
  });

  it("identifies its own playback stream by process id, not by headcount", () => {
    const ours = { "application.process.id": 4242, "application.name": "mpv" };
    const theirs = { "application.process.id": 99, "application.name": "spotify" };
    // Another mpv, started by the user: same name, different process.
    const otherMpv = { "application.process.id": 99, "application.name": "mpv" };

    assertEqual(api.mediaNodeOwnership(ours, 4242, "mpv"), "own");
    assertEqual(api.mediaNodeOwnership(theirs, 4242, "mpv"), "other");
    assertEqual(api.mediaNodeOwnership(otherMpv, 4242, "mpv"), "other",
      "a pid that does not match is somebody else, whatever it is called");
  });

  it("falls back to the name only when a stream publishes no process id", () => {
    assertEqual(api.mediaNodeOwnership({ "application.name": "mpv" }, 4242, "mpv"), "maybe");
    assertEqual(api.mediaNodeOwnership({ "node.name": "Spotify" }, 4242, "mpv"), "other");
    assertEqual(api.mediaNodeOwnership({}, 4242, "mpv"), "other",
      "a stream with nothing to identify it is not assumed to be ours");
  });

  it("labels a source without spelling the whole thing out", () => {
    assertEqual(api.mediaLabelFor("https://www.youtube.com/watch?v=jfKfPfyJRdk", HOME_DIR),
      "www.youtube.com");
    assertEqual(api.mediaLabelFor("~/Music/lofi", HOME_DIR), "lofi");
    assertEqual(api.mediaLabelFor("", HOME_DIR), "");
  });
});

run();
