// Specs for the local signal probe. These run the real helper against the real
// /proc on this machine, so they check shape, cost, and the false-positive
// guards rather than asserting which applications happen to be open.

const { execFileSync } = require("child_process");
const path = require("path");
const { describe, it, assert, assertEqual, assertBelow, run } = require("./harness");

const PROBE = path.join(__dirname, "..", "helpers", "probe.py");

function probe() {
  const started = Date.now();
  const raw = execFileSync("python3", [PROBE], { encoding: "utf8", timeout: 10000 });
  return { data: JSON.parse(raw), ms: Date.now() - started, raw };
}

const result = probe();

describe("Probe output", () => {
  it("returns one JSON object with every expected key", () => {
    for (const key of ["processes", "ports", "projects", "games", "devices", "camera"]) {
      assert(key in result.data, `missing key: ${key}`);
    }
    assert(Array.isArray(result.data.processes));
    assert(Array.isArray(result.data.ports));
    assert(Array.isArray(result.data.projects));
    assert(Array.isArray(result.data.games));
  });

  it("did not report an error", () => {
    assertEqual(result.data.error, undefined, result.data.error);
  });

  it("finds the processes of this session", () => {
    assert(result.data.processes.length > 0, "no processes found at all");
    const names = result.data.processes.map((entry) => entry.name);
    assert(names.includes("python3") || names.includes("node"),
      "the test runner itself should be visible");
  });

  it("deduplicates: one entry per executable, with a count", () => {
    const names = result.data.processes.map((entry) => entry.name);
    assertEqual(new Set(names).size, names.length, "duplicate process names in the output");
    for (const entry of result.data.processes) {
      assert(entry.count >= 1, `${entry.name} has no count`);
    }
  });

  it("costs a fraction of a detection interval", () => {
    assertBelow(result.ms, 1500, "the probe is too slow to poll");
  });

  it("captures command lines only for runtimes and launchers", () => {
    const withCmdline = result.data.processes.filter((entry) => entry.cmdline);
    const runtimes = /^(node|nodejs|bun|deno|python3?|python3\.\d+|ruby|perl|java|electron|sh|bash|zsh|fish|wine.*|proton|steam.*|npm|pnpm|yarn|uv|poetry|cargo|go|dotnet|flatpak|gamescope|lutris|heroic|bottles|reaper)$|\.exe$/i;
    for (const entry of withCmdline) {
      assert(runtimes.test(entry.name),
        `${entry.name} should not have had its command line captured`);
    }
  });

  it("captures working directories only for development and creative tools", () => {
    const withCwd = result.data.processes.filter((entry) => entry.cwd);
    for (const entry of withCwd) {
      assert(!/^(systemd|dbus-broker|pipewire|wireplumber|Hyprland|Xwayland)/.test(entry.name),
        `${entry.name} should not have had its cwd read`);
    }
  });

  it("reports only plausible listening ports", () => {
    for (const port of result.data.ports) {
      assert(Number.isInteger(port) && port > 0 && port < 65536, `bad port: ${port}`);
    }
  });

  it("reports projects with a path, a name, and its markers", () => {
    for (const project of result.data.projects) {
      assert(typeof project.path === "string" && project.path.startsWith("/"));
      assert(typeof project.name === "string" && project.name.length > 0);
      assert(Array.isArray(project.markers) && project.markers.length > 0);
      assert(typeof project.isGit === "boolean");
    }
  });

  it("never mistakes launcher plumbing for a game", () => {
    for (const game of result.data.games) {
      assert(!/^(steam|steamwebhelper|reaper|proton|wineserver|lutris|heroic|gamescope)$/i.test(game),
        `${game} is launcher plumbing, not a game`);
    }
  });

  it("leaks nothing sensitive into its output", () => {
    const text = result.raw;
    for (const secret of ["PASSWORD", "SECRET_KEY", "BEGIN PRIVATE KEY", "ssh-rsa", "Bearer "]) {
      assert(text.indexOf(secret) === -1, `probe output contains ${secret}`);
    }
  });
});

describe("Probe source", () => {
  const source = require("fs").readFileSync(PROBE, "utf8");

  it("opens no sockets and makes no requests", () => {
    for (const forbidden of ["import socket", "urllib", "requests", "http.client", "subprocess"]) {
      assert(source.indexOf(forbidden) === -1, `probe.py must not use ${forbidden}`);
    }
  });

  it("writes nothing to disk", () => {
    assert(!/open\([^)]*["'][wa]/.test(source), "probe.py must not open a file for writing");
  });

  it("reads no environment beyond the home directory", () => {
    const envReads = source.match(/os\.environ|getenv/g) || [];
    assertEqual(envReads.length, 0, "probe.py must not read environment variables");
  });
});

run();
