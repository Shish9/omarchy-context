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
// rather than guessed at, and the character class excludes whitespace, quotes,
// backticks, and the shell metacharacters that would matter if this ever did
// reach a shell.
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

// A local source must resolve to somewhere inside the home directory. The ".."
// check is what makes that true rather than merely likely: "$HOME/../../etc"
// starts with $HOME and is still not inside it.
function mediaIsLocalPath(source, home) {
  var expanded = mediaExpandHome(source, home);
  var root = String(home || "");
  if (!root || !expanded) return false;
  if (expanded.indexOf(" ") !== -1) return false;
  if (expanded.indexOf("..") !== -1) return false;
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
