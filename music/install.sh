#!/bin/bash
#
# Install the Omarchy Context music bar.
#
# This is a second, widget-only plugin: Omarchy gives each plugin id exactly one
# bar widget, and the now-playing readout wants its own slot, its own section,
# and its own off switch rather than a corner of the context indicator.
#
# It reads the context engine's service and MPRIS. It plays nothing itself, so
# there is nothing here to leave running behind you: disabling the widget stops
# the display, never the music.

set -uo pipefail

PLUGIN_ID="omarchy-context.music"
ENGINE_ID="omarchy-context.engine"
SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$PLUGIN_ID"

ASSUME_YES=0
SECTION="center"

for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    --section=*) SECTION="${arg#*=}" ;;
    -h|--help)
      cat <<USAGE
Usage: ./music/install.sh [--yes] [--section=left|center|right]

  --yes        Do not prompt
  --section    Where the music bar lands (default: center)
USAGE
      exit 0 ;;
  esac
done

step()  { printf '\033[1m::\033[0m %s\n' "$*"; }
ok()    { printf '   \033[32m✓\033[0m %s\n' "$*"; }
warn()  { printf '   \033[33m!\033[0m %s\n' "$*"; }
fail()  { printf '   \033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }

confirm() {
  (( ASSUME_YES )) && return 0
  read -r -p "   $1 [Y/n] " answer
  [[ -z $answer || $answer == [Yy]* ]]
}

# ----------------------------------------------------------- 1. prerequisites

step "Checking prerequisites"
[[ $EUID -ne 0 ]] || fail "do not run this as root; the plugin installs into your own config"
[[ -n ${OMARCHY_PATH:-} ]] || fail "OMARCHY_PATH is not set; run this from inside a graphical Omarchy session"
[[ -f "$OMARCHY_PATH/shell/services/PluginRegistry.qml" ]] \
  || fail "this Omarchy is older than the shell plugin system (Omarchy 4+ is required)"

for tool in omarchy omarchy-shell jq; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is required but was not found"
done
ok "Omarchy shell plugin system present"

# The widget is a view onto the engine's playback state. Without the engine
# installed it would render nothing at all, forever, which is worse than saying
# so now.
if [[ ! -d "${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$ENGINE_ID" ]]; then
  warn "$ENGINE_ID is not installed"
  warn "the music bar only ever shows music that the context engine started"
  confirm "Install the music bar anyway?" || fail "cancelled — run ./install.sh first"
else
  ok "context engine found"
fi

if ! omarchy plugin validate "$SOURCE_DIR" >/dev/null 2>&1; then
  omarchy plugin validate "$SOURCE_DIR"
  fail "the manifest failed Omarchy's own validation"
fi
ok "manifest validates against the Omarchy plugin schema"

if [[ ! -e /etc/mpv/scripts/mpris.so ]] && ! ls /usr/lib/mpv/mpris.so >/dev/null 2>&1; then
  warn "mpv-mpris was not found; the bar will show the stream host instead of track titles"
fi

# --------------------------------------------------------------- 2. install

step "Installing the music bar"
if [[ -d $PLUGIN_DIR ]]; then
  confirm "$PLUGIN_DIR already exists. Replace it?" || fail "cancelled"
  rm -rf "$PLUGIN_DIR"
fi

mkdir -p "$PLUGIN_DIR" || fail "could not create $PLUGIN_DIR"
for item in manifest.json BarWidget.qml; do
  cp "$SOURCE_DIR/$item" "$PLUGIN_DIR/" || fail "could not copy $item"
done

# The shell refuses to load a plugin folder containing symlinks.
if link=$(find "$PLUGIN_DIR" -type l -print -quit 2>/dev/null) && [[ -n $link ]]; then
  fail "a symlink ended up inside the plugin folder: $link"
fi
ok "plugin files in $PLUGIN_DIR"

# ---------------------------------------------------------------- 3. enable

step "Enabling the widget"
omarchy-shell -q shell rescanPlugins >/dev/null 2>&1
sleep 1

if omarchy plugin list --json 2>/dev/null | jq -e --arg id "$PLUGIN_ID" \
    'any(.[]; .id == $id and (.enabled // false))' >/dev/null 2>&1; then
  ok "already enabled"
elif omarchy plugin enable "$PLUGIN_ID" --section "$SECTION" >/dev/null 2>&1; then
  ok "enabled in the $SECTION section of the bar"
else
  warn "automatic enable failed; run: omarchy plugin enable $PLUGIN_ID --section $SECTION"
fi

omarchy-shell -q shell rescanPlugins >/dev/null 2>&1

# ----------------------------------------------------------- 4. health check

step "Health check"
if omarchy plugin list --json 2>/dev/null | jq -e --arg id "$PLUGIN_ID" \
    'any(.[]; .id == $id)' >/dev/null 2>&1; then
  ok "the shell can see the plugin"
else
  warn "the shell does not list the plugin yet; run 'omarchy restart shell'"
fi

echo
echo "  The music bar is installed."
echo
echo "  It appears in the bar only while a context is playing something, and"
echo "  hides itself again when the music stops."
echo
echo "    󰒭 in the bar   skip to the next source"
echo "    left click     open the panel: volume, sources, skip, stop"
echo "    middle click   pause or resume"
echo "    right click    stop the music"
echo "    scroll         volume"
echo
echo "  Nothing plays until you turn on 'Play a context's music automatically'"
echo "  in the context panel's Settings and give a context a media action."
echo
