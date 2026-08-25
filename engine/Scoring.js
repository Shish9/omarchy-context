// Context scoring: turn one signal snapshot into a confidence per context.
//
// Detection is never binary. Every context sums the scores of the signals it
// matched, divides by its saturation point, and reports a 0-100 confidence
// alongside the human-readable list of what matched -- that list is what the
// panel and the suggestion card show, so a user can always see *why*.
//
// Plain ES5-compatible JavaScript. No QML, no Node. See Contexts.js.

// ------------------------------------------------------------------ helpers

function scLower(value) {
  return String(value === undefined || value === null ? "" : value).toLowerCase();
}

function scHasAny(haystack, needles) {
  if (!haystack || !needles) return false;
  for (var i = 0; i < needles.length; i++) {
    if (haystack.indexOf(needles[i]) !== -1) return true;
  }
  return false;
}

// A process matches on its normalized name (basename of comm/exe) or on any
// token of its command line. Matching the name exactly rather than by
// substring is what keeps "node" from matching "nodejs-doc-viewer" and, more
// importantly, keeps a `grep`-style detector from firing on its own arguments.
function scMatchProcess(signals, names) {
  var out = [];
  var procs = signals.processes || [];
  for (var i = 0; i < names.length; i++) {
    var wanted = scLower(names[i]);
    for (var j = 0; j < procs.length; j++) {
      if (scLower(procs[j].name) === wanted) { out.push(procs[j].name); break; }
    }
  }
  return out;
}

// Command-line keyword matching, used only where a tool runs under a generic
// interpreter name (an `npm run dev` shows up as `node`). Deliberately narrow.
function scMatchCommandKeyword(signals, keywords) {
  var out = [];
  var procs = signals.processes || [];
  for (var i = 0; i < procs.length; i++) {
    var line = scLower(procs[i].cmdline);
    if (line && scHasAny(line, keywords)) out.push(procs[i].name);
  }
  return out;
}

function scMatchApp(signals, appIds) {
  var out = [];
  var windows = signals.windows || [];
  for (var i = 0; i < appIds.length; i++) {
    var wanted = scLower(appIds[i]);
    for (var j = 0; j < windows.length; j++) {
      if (scLower(windows[j].appId) === wanted) { out.push(windows[j].appId); break; }
    }
  }
  return out;
}

function scMatchTitle(signals, needles) {
  var out = [];
  var windows = signals.windows || [];
  for (var i = 0; i < windows.length; i++) {
    var title = scLower(windows[i].title);
    if (title && scHasAny(title, needles.map(scLower))) out.push(windows[i].title);
  }
  return out;
}

function scMatchPort(signals, ports) {
  var out = [];
  var listening = signals.ports || [];
  for (var i = 0; i < ports.length; i++) {
    if (listening.indexOf(Number(ports[i])) !== -1) out.push(Number(ports[i]));
  }
  return out;
}

function scMatchProjectMarkers(signals, markers) {
  var out = [];
  var projects = signals.projects || [];
  for (var i = 0; i < projects.length; i++) {
    var found = projects[i].markers || [];
    for (var m = 0; m < markers.length; m++) {
      if (found.indexOf(markers[m]) !== -1 && out.indexOf(markers[m]) === -1) out.push(markers[m]);
    }
  }
  return out;
}

// Paths are compared after ~ expansion and trailing-slash normalization, and a
// project matches when it sits at or under the configured directory.
function scNormalizePath(path, home) {
  var value = String(path || "");
  if (value.charAt(0) === "~") value = String(home || "") + value.slice(1);
  while (value.length > 1 && value.charAt(value.length - 1) === "/") value = value.slice(0, -1);
  return value;
}

function scMatchPath(signals, paths, home) {
  var out = [];
  var projects = signals.projects || [];
  for (var i = 0; i < paths.length; i++) {
    var wanted = scNormalizePath(paths[i], home);
    if (!wanted) continue;
    for (var j = 0; j < projects.length; j++) {
      var actual = scNormalizePath(projects[j].path, home);
      if (actual === wanted || actual.indexOf(wanted + "/") === 0) { out.push(projects[j].path); break; }
    }
  }
  return out;
}

function scTimeToMinutes(text) {
  var parts = String(text || "").split(":");
  var hours = parseInt(parts[0], 10);
  var minutes = parseInt(parts[1], 10);
  if (!isFinite(hours)) return -1;
  return hours * 60 + (isFinite(minutes) ? minutes : 0);
}

// A window that wraps past midnight ("22:00" to "02:00") is still one window.
function scTimeInRange(nowMinutes, from, to) {
  var start = scTimeToMinutes(from);
  var end = scTimeToMinutes(to);
  if (start < 0 || end < 0) return false;
  if (start <= end) return nowMinutes >= start && nowMinutes <= end;
  return nowMinutes >= start || nowMinutes <= end;
}

// ---------------------------------------------------------------- one signal

// Returns null when the signal did not fire, or { score, label, detail }.
function scoreSignal(signal, signals, options) {
  var home = (options && options.home) || "";
  var hits = [];

  switch (String(signal.type || "")) {
    case "process":
      hits = scMatchProcess(signals, signal.any || []);
      if (hits.length === 0 && signal.cmdline)
        hits = scMatchCommandKeyword(signals, (signal.cmdline || []).map(scLower));
      break;
    case "command":
      hits = scMatchCommandKeyword(signals, (signal.any || []).map(scLower));
      break;
    case "app":
      hits = scMatchApp(signals, signal.any || []);
      break;
    case "title":
      hits = scMatchTitle(signals, signal.any || []);
      break;
    case "port":
      hits = scMatchPort(signals, signal.any || []);
      break;
    case "project":
      hits = scMatchProjectMarkers(signals, signal.markers || []);
      break;
    case "path":
      hits = scMatchPath(signals, signal.any || [], home);
      break;
    case "audio":
      var audio = signals.audio || {};
      if (signal.state === "mic" && audio.micActive) hits = ["microphone"];
      else if (signal.state === "playback" && audio.playbackActive) hits = ["playback"];
      else if (signal.state === "camera" && audio.cameraActive) hits = ["camera"];
      break;
    case "device":
      var devices = signals.devices || {};
      if (devices[signal.device] === true) hits = [signal.device];
      break;
    case "game":
      var games = signals.games || [];
      if (games.length > 0) hits = games.slice(0, 3);
      break;
    case "window":
      var count = (signals.windows || []).length;
      if (count >= Number(signal.minWindows || 1)) hits = [count + " windows"];
      break;
    case "time":
      var minutes = signals.time && isFinite(signals.time.minutes)
        ? signals.time.minutes : -1;
      if (minutes >= 0 && scTimeInRange(minutes, signal.from, signal.to)) hits = ["now"];
      break;
    default:
      return null;
  }

  if (hits.length === 0) return null;
  return {
    score: Number(signal.score || 0),
    label: String(signal.label || signal.type),
    detail: hits.slice(0, 3).join(", ")
  };
}

// ------------------------------------------------------------------- rules
//
// A rule is the declarative WHEN/AND/THEN form: a list of condition strings
// that must all hold (`all`), optionally alongside a list where one is enough
// (`any`). Conditions are "type:value" -- process:steam, audio:mic, game:any,
// path:~/Projects/LifeOS -- so a user can write one without knowing the engine.

function scConditionHolds(condition, signals, options) {
  var text = String(condition || "");
  var split = text.indexOf(":");
  if (split === -1) return false;
  var type = text.slice(0, split);
  var value = text.slice(split + 1);

  switch (type) {
    case "process": return scMatchProcess(signals, [value]).length > 0;
    case "command": return scMatchCommandKeyword(signals, [scLower(value)]).length > 0;
    case "app":     return scMatchApp(signals, [value]).length > 0;
    case "title":   return scMatchTitle(signals, [value]).length > 0;
    case "port":    return scMatchPort(signals, [value]).length > 0;
    case "path":    return scMatchPath(signals, [value], (options && options.home) || "").length > 0;
    case "project": return scMatchProjectMarkers(signals, [value]).length > 0;
    case "audio":
      var audio = signals.audio || {};
      if (value === "mic") return audio.micActive === true;
      if (value === "playback") return audio.playbackActive === true;
      if (value === "camera") return audio.cameraActive === true;
      return false;
    case "device":  return ((signals.devices || {})[value]) === true;
    case "game":    return (signals.games || []).length > 0;
    default: return false;
  }
}

function scoreRule(rule, signals, options) {
  var all = rule.all || [];
  for (var i = 0; i < all.length; i++) {
    if (!scConditionHolds(all[i], signals, options)) return null;
  }
  var any = rule.any || [];
  if (any.length > 0) {
    var satisfied = false;
    for (var j = 0; j < any.length; j++) {
      if (scConditionHolds(any[j], signals, options)) { satisfied = true; break; }
    }
    if (!satisfied) return null;
  }
  if (all.length === 0 && any.length === 0) return null;
  return { score: Number(rule.score || 0), label: String(rule.label || "Rule"), detail: "rule" };
}

// --------------------------------------------------------------- a context

function scoreContext(context, signals, options) {
  var matched = [];
  var total = 0;

  var list = context.signals || [];
  for (var i = 0; i < list.length; i++) {
    var hit = scoreSignal(list[i], signals, options);
    if (hit) { matched.push(hit); total += hit.score; }
  }

  var rules = context.rules || [];
  for (var r = 0; r < rules.length; r++) {
    var ruleHit = scoreRule(rules[r], signals, options);
    if (ruleHit) { matched.push(ruleHit); total += ruleHit.score; }
  }

  var saturation = Number(context.saturation || 100);
  if (!isFinite(saturation) || saturation <= 0) saturation = 100;
  var confidence = Math.max(0, Math.min(100, Math.round((total / saturation) * 100)));

  return {
    id: context.id,
    name: context.name,
    icon: context.icon,
    label: context.label || context.name,
    priority: Number(context.priority || 0),
    raw: total,
    confidence: confidence,
    matched: matched
  };
}

// Score every enabled context, best first.
function scoreAll(contexts, signals, options) {
  var results = [];
  for (var i = 0; i < contexts.length; i++) {
    if (contexts[i].enabled === false) continue;
    results.push(scoreContext(contexts[i], signals, options));
  }
  results.sort(function (a, b) {
    if (b.confidence !== a.confidence) return b.confidence - a.confidence;
    return b.priority - a.priority;
  });
  return results;
}

// Ranking blends confidence with priority so that a strong but low-priority
// context (Spotify playing) cannot displace a weaker high-priority one
// (a game running). The weight is configurable; at 0 it is pure confidence,
// and above ~1 priority dominates outright.
function rankOf(scored, priorityWeight) {
  var weight = priorityWeight === undefined || priorityWeight === null ? 0.5 : Number(priorityWeight);
  return scored.confidence + scored.priority * weight;
}

// The engine's candidate: the highest-ranked context that clears the
// activation threshold. Returns null when nothing is confident enough.
function bestCandidate(results, thresholds) {
  var activate = Number((thresholds && thresholds.activate) || 70);
  var weight = thresholds ? thresholds.priorityWeight : 0.5;
  var best = null;
  var bestRank = -1;
  for (var i = 0; i < results.length; i++) {
    if (results[i].confidence < activate) continue;
    var rank = rankOf(results[i], weight);
    if (rank > bestRank) { bestRank = rank; best = results[i]; }
  }
  return best;
}

function resultFor(results, id) {
  for (var i = 0; i < results.length; i++) {
    if (results[i].id === id) return results[i];
  }
  return null;
}
