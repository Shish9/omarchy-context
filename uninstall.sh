#!/bin/bash
#
# Remove Omarchy Context.
#
# Removes only files this plugin installed. Your contexts, learned rules, and
# history are user data and are kept unless you explicitly ask for them to go.

set -uo pipefail

PLUGIN_ID="omarchy-context.engine"
MUSIC_ID="omarchy-context.music"
PLUGIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$PLUGIN_ID"
MUSIC_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$MUSIC_ID"
BIN="$HOME/.local/bin/omarchy-context"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-context"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy-context"

ASSUME_YES=0
PURGE=0
for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    --purge)  PURGE=1 ;;
    -h|--help)
      echo "Usage: ./uninstall.sh [--yes] [--purge]"
      echo "  --purge  also delete your contexts, learned rules, and history"
      exit 0 ;;
  esac
done

step() { printf '\033[1m::\033[0m %s\n' "$*"; }
ok()   { printf '   \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '   \033[33m!\033[0m %s\n' "$*"; }

confirm() {
  (( ASSUME_YES )) && return 0
  read -r -p "   $1 [y/N] " answer
  [[ $answer == [Yy]* ]]
}

step "Disabling the plugin"
if omarchy plugin disable "$PLUGIN_ID" >/dev/null 2>&1; then
  ok "removed from the bar and from shell.json"
else
  warn "could not disable over IPC; the shell may not be running"
fi

# The music bar is a separate plugin id, and it is only ever installed
# alongside the engine, so it goes out with it rather than being left behind
# rendering nothing.
if [[ -d $MUSIC_DIR ]]; then
  omarchy plugin disable "$MUSIC_ID" >/dev/null 2>&1 && ok "music bar removed from the bar"
fi

step "Removing plugin files"
if [[ -d $PLUGIN_DIR ]]; then
  rm -rf "$PLUGIN_DIR" && ok "$PLUGIN_DIR"
else
  warn "$PLUGIN_DIR was not present"
fi

if [[ -d $MUSIC_DIR ]]; then
  rm -rf "$MUSIC_DIR" && ok "$MUSIC_DIR"
fi

if [[ -f $BIN ]]; then
  rm -f "$BIN" && ok "$BIN"
fi

omarchy-shell -q shell rescanPlugins >/dev/null 2>&1

step "User data"
if (( PURGE )); then
  if confirm "Delete your contexts, learned rules, and history?"; then
    rm -rf "$CONFIG_DIR" "$STATE_DIR"
    ok "user data removed"
  else
    ok "user data kept"
  fi
else
  ok "kept: $CONFIG_DIR"
  ok "kept: $STATE_DIR"
  echo "     (run ./uninstall.sh --purge to remove them too)"
fi

bindings="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/bindings.lua"
if [[ -f $bindings ]] && grep -q "omarchy-context" "$bindings"; then
  warn "a keybinding for Omarchy Context is still in $bindings — remove it by hand"
fi

echo
echo "  Omarchy Context has been removed."
echo
