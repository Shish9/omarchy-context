// Loads the engine's plain-JavaScript core into one scope, the way QML does,
// and gives the specs a tiny assertion vocabulary. No dependencies: this runs
// on the node that is already on the machine, or not at all.

const fs = require("fs");
const path = require("path");

const ENGINE_DIR = path.join(__dirname, "..", "engine");
const SOURCES = ["Contexts.js", "Scoring.js", "Engine.js", "Media.js"];

const source = SOURCES.map((file) =>
  fs.readFileSync(path.join(ENGINE_DIR, file), "utf8")
).join("\n");

const api = new Function(
  source + "\n;return { builtinContexts, createEngine, scoreAll, scoreContext, bestCandidate, resultFor, engineDefaultSettings, mediaCommandFor, mediaLabelFor, mediaDiscountOwnPlayer, mediaSourceIsPlaylist, mediaNodeOwnership, mediaExpandHome };"
)();

const HOME = "/home/tester";

// An empty snapshot, so each spec only spells out the signals it cares about.
function signals(overrides) {
  const base = {
    processes: [],
    windows: [],
    ports: [],
    projects: [],
    games: [],
    audio: { micActive: false, playbackActive: false, cameraActive: false },
    devices: {},
    time: { minutes: 10 * 60, weekday: 3 }
  };
  const merged = Object.assign({}, base, overrides || {});
  merged.processes = (merged.processes || []).map((entry) =>
    typeof entry === "string" ? { name: entry, cmdline: "", cwd: "", count: 1 } : entry
  );
  merged.windows = (merged.windows || []).map((entry) =>
    typeof entry === "string" ? { appId: entry, title: "" } : entry
  );
  return merged;
}

function newEngine(settings) {
  const engine = api.createEngine({ home: HOME });
  engine.setContexts(api.builtinContexts());
  if (settings) engine.setSettings(settings);
  return engine;
}

// Score one snapshot without any state-machine involvement.
function score(snapshot) {
  return api.scoreAll(api.builtinContexts(), snapshot, { home: HOME });
}

function confidenceOf(results, id) {
  const found = api.resultFor(results, id);
  return found ? found.confidence : 0;
}

// ------------------------------------------------------------------ runner

const suites = [];
let failures = 0;
let passes = 0;

function describe(name, body) {
  suites.push({ name, body });
}

function it(name, body) {
  try {
    body();
    passes += 1;
    console.log(`    \x1b[32m✓\x1b[0m ${name}`);
  } catch (error) {
    failures += 1;
    console.log(`    \x1b[31m✗\x1b[0m ${name}`);
    console.log(`      ${error.message}`);
  }
}

function assert(condition, message) {
  if (!condition) throw new Error(message || "assertion failed");
}

function assertEqual(actual, expected, message) {
  if (actual !== expected) {
    throw new Error(`${message || "values differ"}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

function assertAbove(actual, threshold, message) {
  if (!(actual > threshold)) {
    throw new Error(`${message || "value too low"}: expected > ${threshold}, got ${actual}`);
  }
}

function assertBelow(actual, threshold, message) {
  if (!(actual < threshold)) {
    throw new Error(`${message || "value too high"}: expected < ${threshold}, got ${actual}`);
  }
}

function run() {
  for (const suite of suites) {
    console.log(`\n  ${suite.name}`);
    suite.body();
  }
  console.log(`\n  ${passes} passed, ${failures} failed\n`);
  process.exit(failures === 0 ? 0 : 1);
}

module.exports = {
  api, HOME, signals, newEngine, score, confidenceOf,
  describe, it, assert, assertEqual, assertAbove, assertBelow, run
};
