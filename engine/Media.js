// Turning a configured media source into a command line.
//
// This is the only place in the plugin that builds an argument vector out of
// something a user wrote in a config file, so it is deliberately its own file
// with its own tests. Two rules hold everything together:
//
//   1. The source is either an http(s) URL or a path inside the user's home.
//      Nothing else is playable -- not file://, not a relative path, not a
//      path that climbs out of $HOME, not a shell fragment.
//   2. The result is an argv array. It is never a string, so there is never a
//      shell to inject into: the worst a malformed source can do is fail
//      validation and play nothing.
//
// Plain ES5-compatible JavaScript, shared by QML and the Node tests.

// http(s) only. A scheme-relative "//host/x" or a bare "host/x" is refused
// rather than guessed at.
//
// The character class is RFC 3986's, which is to say it is the set of things
// that can legally appear in a URL -- and that set does include ' & ; ( ) and
// $. It is not a shell-safety filter and is not relied on as one: rule 2 above
// is what makes those characters inert, since the result is an argv array and
// never a command string. What this pattern does exclude is whitespace,
// backticks, and anything outside ASCII, none of which belong in a URL a user
// pasted from a browser.
var MEDIA_URL_PATTERN = /^https?:\/\/[A-Za-z0-9._~:\/?#\[\]@!$&'()*+,;=%-]{1,1024}$/;

// A single leading ~ expands; anything else is taken literally.
function mediaExpandHome(source, home) {
  var value = String(source || "");
  if (value === "~") return String(home || "");
  if (value.indexOf("~/") === 0) return String(home || "") + value.slice(1);
  return value;
}

function mediaIsUrl(source) {
  return MEDIA_URL_PATTERN.test(String(source || ""));
}

// A local source must resolve to somewhere inside the home directory.
//
// The ".." check is what makes that true rather than merely likely --
// "$HOME/../../etc" starts with $HOME and is still not inside it -- and it is
// done segment by segment so that a folder honestly named "Vol..2" stays
// playable. This checks the path as written; a symlink inside $HOME still
// points wherever it points, which is the same trust the user already extends
// to anything under their own home.
//
// Spaces are deliberately allowed. The result is an argv array, so
// "~/Music/Lo Fi Beats" is exactly one argument, and refusing it would rule
// out most real music folders for no benefit. Control characters are refused:
// they cannot appear in a path worth playing and would wreck any log line
// this ends up in.
function mediaIsLocalPath(source, home) {
  var expanded = mediaExpandHome(source, home);
  var root = String(home || "");
  if (!root || !expanded) return false;
  if (/[\u0000-\u001f\u007f]/.test(expanded)) return false;
  var segments = expanded.split("/");
  for (var i = 0; i < segments.length; i++) {
    if (segments[i] === "..") return false;
  }
  if (expanded.charAt(0) !== "/") return false;
  return expanded === root || expanded.indexOf(root + "/") === 0;
}

// A path with no file extension on its last segment is treated as a folder, so
// it gets shuffled. Guessing wrong is harmless -- mpv shuffles a one-item
// playlist into itself.
function mediaLooksLikeFolder(path) {
  var segments = String(path || "").split("/");
  var last = segments[segments.length - 1];
  return last.indexOf(".") === -1;
}

// Does mpv get a real playlist out of this source, or one endless track?
//
// It matters for the skip button. Each source is its own mpv invocation with a
// single argument, so a URL or a lone file is a one-entry playlist -- and
// because the command carries --loop-playlist=inf, mpv still advertises
// CanGoNext over MPRIS for it. Taking that at face value makes "next" restart
// the very thing the listener wanted to get away from. Only a folder is an
// actual list mpv can move through.
function mediaSourceIsPlaylist(source, home) {
  var raw = String(source || "").trim();
  if (!raw || mediaIsUrl(raw)) return false;
  if (!mediaIsLocalPath(raw, home)) return false;
  return mediaLooksLikeFolder(mediaExpandHome(raw, home));
}

// Build the argv for a source, or null when it is not playable.
//
//   volume  optional 0-100, clamped; omitted entirely when not given, so mpv
//           keeps whatever the user's own configuration says.
function mediaCommandFor(source, home, volume) {
  var raw = String(source || "").trim();
  if (!raw) return null;

  var command = ["mpv", "--no-video", "--no-terminal", "--really-quiet",
                 "--idle=no", "--loop-playlist=inf"];

  if (mediaIsUrl(raw)) {
    // Audio-only for anything yt-dlp has to resolve: pulling a 1080p video
    // stream to listen to it would be the single most expensive thing this
    // plugin ever did.
    command.push("--ytdl-format=bestaudio/best");
    command.push(raw);
  } else if (mediaIsLocalPath(raw, home)) {
    var expanded = mediaExpandHome(raw, home);
    if (mediaLooksLikeFolder(expanded)) command.push("--shuffle");
    command.push(expanded);
  } else {
    return null;
  }

  if (volume !== undefined && volume !== null && isFinite(Number(volume))) {
    var level = Math.max(0, Math.min(100, Math.round(Number(volume))));
    // Inserted before the source so mpv reads it as an option, not a file.
    command.splice(command.length - 1, 0, "--volume=" + level);
  }

  return command;
}

// What the panel and the CLI show while something is playing. A URL is shown
// by host rather than in full: a playlist id is not interesting, and a long
// query string would blow out a one-line status.
function mediaLabelFor(source, home) {
  var raw = String(source || "").trim();
  if (!raw) return "";
  if (mediaIsUrl(raw)) {
    var match = raw.match(/^https?:\/\/([^\/?#]+)/);
    return match ? match[1] : "stream";
  }
  var expanded = mediaExpandHome(raw, home);
  var segments = expanded.split("/");
  return segments[segments.length - 1] || expanded;
}

// The player this plugin started is not something the user chose to run, so it
// must not be read back as a signal: an `mpv` launched by a context would
// otherwise register as "video player" and push the Media context up on the
// very next tick -- a detector reacting to its own output.
//
// Exactly one instance is discounted, by name. A second mpv the user started
// themselves still counts, because that one really is evidence.
function mediaDiscountOwnPlayer(processes, playerName) {
  var list = processes || [];
  var name = String(playerName || "");
  if (!name) return list;

  var out = [];
  var discounted = false;
  for (var i = 0; i < list.length; i++) {
    var entry = list[i];
    if (!discounted && entry && entry.name === name) {
      discounted = true;
      var remaining = Number(entry.count === undefined ? 1 : entry.count) - 1;
      if (remaining <= 0) continue;
      out.push({ name: entry.name, cmdline: entry.cmdline, cwd: entry.cwd, count: remaining });
      continue;
    }
    out.push(entry);
  }
  return out;
}

// Which Pipewire playback stream is the one we started?
//
// The old answer was a headcount: "if our player is running, one of these
// streams is ours, so discount one." That was wrong in both directions. For
// the first seconds of a URL, yt-dlp is still resolving and mpv has produced
// no stream at all, so the one being discounted was the user's -- their music
// went undetected because ours had not started yet. A muted player of ours was
// not in the count to begin with and got subtracted anyway.
//
// So match the stream to the process instead. A pid is exact; when a node
// publishes none, the application name is the only handle left, and the caller
// treats that as a "maybe" it will spend exactly once.
//
//   "own"    this stream is certainly the player we started
//   "maybe"  it could be, on name alone, with no pid to confirm it
//   "other"  it is somebody else's, and it counts as evidence
function mediaNodeOwnership(properties, pid, playerName) {
  var props = properties || {};
  var ownPid = Number(pid);
  var nodePid = Number(props["application.process.id"]);

  if (isFinite(ownPid) && ownPid > 0 && isFinite(nodePid) && nodePid > 0) {
    return nodePid === ownPid ? "own" : "other";
  }

  var name = String(playerName || "").toLowerCase();
  if (!name) return "other";
  var app = String(props["application.name"] || props["node.name"] || "").toLowerCase();
  return app.indexOf(name) !== -1 ? "maybe" : "other";
}
