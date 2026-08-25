// The Context Engine: state machine, hysteresis, suggestions, and learning.
//
// Pure ES5-compatible JavaScript with no I/O and no clock of its own -- every
// tick is handed the current signal snapshot and the current time. That is
// what makes the whole engine testable from Node without a compositor, and it
// is why the QML side stays a thin shell around it.
//
// States: IDLE -> DETECTING -> SUGGESTED -> ACTIVE, plus TRANSITIONING while a
// switch applies its actions and EXITING while a context is losing its grip.

function engineDefaultSettings() {
  return {
    enabled: true,
    detection: {
      processes: true,
      windows: true,
      projects: true,
      audio: true,
      time: true
    },
    thresholds: {
      activate: 70,          // confidence needed to become a candidate
      exit: 40,              // active context drops out below this
      debounceMs: 8000,      // candidate must hold steady this long
      exitGraceMs: 30000,    // and stay weak this long before it is dropped
      cooldownMs: 60000,     // no second automatic switch inside this window
      priorityWeight: 0.5    // how much priority outweighs raw confidence
    },
    suggestions: {
      enabled: true,
      snoozeMs: 900000       // "Ignore" silences one context for 15 minutes
    },
    learning: {
      enabled: true,
      autoAfterAccepts: 3    // accept this many times and it offers to automate
    },
    automation: {
      workspaces: false,
      launchApps: false,
      closeApps: false,
      audio: false,
      notifications: false
    },
    privacy: {
      history: true,
      localOnly: true
    },
    ui: {
      indicator: true,
      notifications: true
    }
  };
}

function engineMerge(base, override) {
  if (!override || typeof override !== "object") return base;
  var out = {};
  for (var key in base) {
    var mine = base[key];
    var theirs = override[key];
    if (mine && typeof mine === "object" && !Array.isArray(mine)) {
      out[key] = engineMerge(mine, theirs);
    } else {
      out[key] = theirs === undefined || theirs === null ? mine : theirs;
    }
  }
  for (var extra in override) {
    if (out[extra] === undefined) out[extra] = override[extra];
  }
  return out;
}

function createEngine(options) {
  // Scoring lives in Scoring.js. QML gives every imported .js its own scope, so
  // the host passes the three entry points in; under Node (and in the tests)
  // everything shares one scope and the globals are picked up automatically.
  var scoreAllFn = (options && options.scoreAll)
    || (typeof scoreAll === "function" ? scoreAll : null);
  var bestCandidateFn = (options && options.bestCandidate)
    || (typeof bestCandidate === "function" ? bestCandidate : null);
  var resultForFn = (options && options.resultFor)
    || (typeof resultFor === "function" ? resultFor : null);

  var engine = {
    home: (options && options.home) || "",
    settings: engineDefaultSettings(),
    contexts: [],
    learning: {},

    state: "IDLE",
    activeId: "",
    activeSince: 0,
    activeManual: false,
    lockedId: "",
    holdUntil: 0,          // temporary context expiry, 0 = no expiry

    results: [],
    suggestion: null,

    // Transition bookkeeping.
    candidateId: "",
    candidateSince: -1,
    weakSince: -1,
    cooldownUntil: 0,
    snoozedUntil: {},

    lastTickMs: 0
  };

  // ------------------------------------------------------------ configuration

  engine.setSettings = function (patch) {
    engine.settings = engineMerge(engineDefaultSettings(), patch || {});
  };

  engine.setContexts = function (list) {
    engine.contexts = Array.isArray(list) ? list : [];
  };

  engine.setLearning = function (data) {
    engine.learning = (data && typeof data === "object") ? data : {};
  };

  engine.contextById = function (id) {
    for (var i = 0; i < engine.contexts.length; i++) {
      if (engine.contexts[i].id === id) return engine.contexts[i];
    }
    return null;
  };

  engine.learningFor = function (id) {
    var entry = engine.learning[id];
    if (!entry) entry = { accepted: 0, ignored: 0, auto: false };
    return entry;
  };

  engine.isAutomatic = function (id) {
    if (!engine.settings.learning.enabled) return false;
    return engine.learningFor(id).auto === true;
  };

  // ------------------------------------------------------------------- events

  function emit(events, type, payload) {
    var event = { type: type };
    for (var key in (payload || {})) event[key] = payload[key];
    events.push(event);
    return event;
  }

  function setState(events, next) {
    if (engine.state === next) return;
    engine.state = next;
    emit(events, "state", { state: next });
  }

  // ------------------------------------------------------------- transitions

  function applyActivation(events, id, nowMs, opts) {
    var context = engine.contextById(id);
    if (!context) return false;
    var previous = engine.activeId;
    setState(events, "TRANSITIONING");
    engine.activeId = id;
    engine.activeSince = nowMs;
    engine.activeManual = !!(opts && opts.manual);
    engine.holdUntil = (opts && opts.untilMs) ? Number(opts.untilMs) : 0;
    engine.suggestion = null;
    engine.candidateId = id;
    engine.candidateSince = nowMs;
    engine.weakSince = -1;
    engine.cooldownUntil = nowMs + Number(engine.settings.thresholds.cooldownMs || 0);
    setState(events, "ACTIVE");
    emit(events, "activated", {
      id: id,
      previous: previous,
      context: context,
      confidence: (resultForFn(engine.results, id) || {}).confidence || 0,
      manual: engine.activeManual,
      untilMs: engine.holdUntil
    });
    return true;
  }

  function applyDeactivation(events, nowMs, reason) {
    if (!engine.activeId) return false;
    var previous = engine.activeId;
    setState(events, "EXITING");
    engine.activeId = "";
    engine.activeManual = false;
    engine.holdUntil = 0;
    engine.weakSince = -1;
    engine.cooldownUntil = nowMs + Number(engine.settings.thresholds.cooldownMs || 0);
    emit(events, "deactivated", { id: previous, reason: reason || "signals-lost" });
    setState(events, "IDLE");
    return true;
  }

  // -------------------------------------------------------------- public API

  engine.activate = function (id, nowMs, opts) {
    var events = [];
    if (!engine.contextById(id)) return { ok: false, events: events, error: "unknown context: " + id };
    if (engine.lockedId && engine.lockedId !== id && !(opts && opts.force))
      return { ok: false, events: events, error: "context locked to " + engine.lockedId };
    applyActivation(events, id, nowMs, opts || { manual: true });
    return { ok: true, events: events };
  };

  engine.deactivate = function (nowMs, reason) {
    var events = [];
    engine.lockedId = "";
    applyDeactivation(events, nowMs, reason || "manual");
    return { ok: true, events: events };
  };

  engine.lock = function (id, nowMs) {
    var events = [];
    var target = id || engine.activeId;
    if (!target) return { ok: false, events: events, error: "no context to lock" };
    if (!engine.contextById(target)) return { ok: false, events: events, error: "unknown context: " + target };
    if (engine.activeId !== target) applyActivation(events, target, nowMs, { manual: true });
    engine.lockedId = target;
    emit(events, "locked", { id: target });
    return { ok: true, events: events };
  };

  engine.unlock = function () {
    var events = [];
    var was = engine.lockedId;
    engine.lockedId = "";
    if (was) emit(events, "unlocked", { id: was });
    return { ok: true, events: events };
  };

  // Suggestion responses. "Always" is the whole learning system: it flips one
  // bit that the next detection reads. Nothing leaves the machine.
  engine.respond = function (id, answer, nowMs) {
    var events = [];
    var entry = engine.learningFor(id);
    var record = { accepted: entry.accepted || 0, ignored: entry.ignored || 0, auto: entry.auto === true };

    if (answer === "switch" || answer === "always") {
      record.accepted = record.accepted + 1;
      if (answer === "always") record.auto = true;
      else if (engine.settings.learning.enabled
        && record.accepted >= Number(engine.settings.learning.autoAfterAccepts || 3)) {
        emit(events, "offer-automatic", { id: id, accepted: record.accepted });
      }
      engine.learning[id] = record;
      emit(events, "learning", { id: id, record: record });
      applyActivation(events, id, nowMs, { manual: false });
    } else {
      record.ignored = record.ignored + 1;
      engine.learning[id] = record;
      engine.snoozedUntil[id] = nowMs + Number(engine.settings.suggestions.snoozeMs || 0);
      engine.suggestion = null;
      emit(events, "learning", { id: id, record: record });
      emit(events, "suggestion-dismissed", { id: id });
      setState(events, engine.activeId ? "ACTIVE" : "DETECTING");
    }
    return { ok: true, events: events };
  };

  engine.resetLearning = function () {
    engine.learning = {};
    engine.snoozedUntil = {};
    return { ok: true, events: [] };
  };

  // ------------------------------------------------------------------- tick

  // One detection pass. `signals` is the snapshot from the probes; `nowMs` is
  // the wall clock. Returns the events the host should act on.
  engine.tick = function (signals, nowMs) {
    var events = [];
    engine.lastTickMs = nowMs;

    if (!engine.settings.enabled) {
      engine.results = [];
      setState(events, "IDLE");
      return events;
    }

    engine.results = scoreAllFn(engine.contexts, signals || {}, { home: engine.home });
    var thresholds = engine.settings.thresholds;

    // A temporary context expires on its own, whether or not it is locked.
    if (engine.holdUntil && nowMs >= engine.holdUntil) {
      engine.lockedId = "";
      applyDeactivation(events, nowMs, "expired");
    }

    // A locked context ignores detection entirely; that is the point of it.
    if (engine.lockedId) {
      setState(events, "ACTIVE");
      return events;
    }

    var candidate = bestCandidateFn(engine.results, thresholds);

    // Does the active context still hold up? Below the exit threshold it has
    // to stay weak for the whole grace period -- a momentary dip while a build
    // restarts is not a reason to tear the desktop down.
    if (engine.activeId) {
      var active = resultForFn(engine.results, engine.activeId);
      var weak = !active || active.confidence < Number(thresholds.exit || 40);
      if (weak && !engine.activeManual) {
        if (engine.weakSince < 0) engine.weakSince = nowMs;
        if (nowMs - engine.weakSince >= Number(thresholds.exitGraceMs || 0)) {
          applyDeactivation(events, nowMs, "signals-lost");
        } else {
          setState(events, "EXITING");
        }
      } else {
        engine.weakSince = -1;
        if (engine.state === "EXITING") setState(events, "ACTIVE");
      }
    }

    // Track how long the current candidate has held the top spot. Any change
    // restarts the clock, which is the debounce that stops flapping.
    if (!candidate) {
      engine.candidateId = "";
      engine.candidateSince = -1;
    } else if (candidate.id !== engine.candidateId) {
      engine.candidateId = candidate.id;
      engine.candidateSince = nowMs;
    }

    var settled = candidate
      && engine.candidateSince >= 0
      && (nowMs - engine.candidateSince) >= Number(thresholds.debounceMs || 0);

    if (settled && candidate.id !== engine.activeId) {
      var snoozed = Number(engine.snoozedUntil[candidate.id] || 0) > nowMs;
      var cooling = nowMs < engine.cooldownUntil;

      if (engine.isAutomatic(candidate.id) && !cooling) {
        applyActivation(events, candidate.id, nowMs, { manual: false });
      } else if (!snoozed && !cooling && engine.settings.suggestions.enabled) {
        var alreadySuggested = engine.suggestion && engine.suggestion.id === candidate.id;
        if (!alreadySuggested) {
          engine.suggestion = {
            id: candidate.id,
            name: candidate.name,
            icon: candidate.icon,
            confidence: candidate.confidence,
            matched: candidate.matched,
            alternatives: engine.results.slice(0, 3),
            createdAt: nowMs
          };
          setState(events, "SUGGESTED");
          emit(events, "suggest", { suggestion: engine.suggestion });
        }
      }
    }

    // A suggestion whose context has faded is withdrawn rather than left up.
    if (engine.suggestion) {
      var still = resultForFn(engine.results, engine.suggestion.id);
      if (!still || still.confidence < Number(thresholds.activate || 70)) {
        var goneId = engine.suggestion.id;
        engine.suggestion = null;
        emit(events, "suggestion-dismissed", { id: goneId, reason: "faded" });
      }
    }

    if (!engine.activeId && !engine.suggestion) {
      var anySignal = engine.results.length > 0 && engine.results[0].confidence > 0;
      setState(events, anySignal ? "DETECTING" : "IDLE");
    } else if (engine.activeId && !engine.suggestion && engine.state !== "EXITING") {
      setState(events, "ACTIVE");
    }

    return events;
  };

  // ---------------------------------------------------------------- snapshot

  // The single read model every consumer uses: the panel, the CLI, and the
  // indicator all render this and nothing else.
  engine.snapshot = function () {
    var active = engine.activeId ? resultForFn(engine.results, engine.activeId) : null;
    var context = engine.activeId ? engine.contextById(engine.activeId) : null;
    return {
      state: engine.state,
      enabled: engine.settings.enabled === true,
      active: engine.activeId ? {
        id: engine.activeId,
        name: context ? context.name : engine.activeId,
        icon: context ? context.icon : "",
        label: context ? (context.label || context.name) : engine.activeId,
        confidence: active ? active.confidence : 0,
        matched: active ? active.matched : [],
        since: engine.activeSince,
        manual: engine.activeManual,
        untilMs: engine.holdUntil
      } : null,
      locked: engine.lockedId ? engine.lockedId : "",
      suggestion: engine.suggestion,
      results: engine.results,
      automation: engine.settings.automation,
      learning: engine.learning
    };
  };

  return engine;
}
