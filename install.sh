#!/bin/bash
#
# Install Omarchy Context as a native Omarchy shell plugin.
#
# This never touches Omarchy core. It copies the plugin into the user's own
# plugin directory, puts the CLI on PATH, asks the running shell to pick it up,
# and then checks that it actually answers. No sudo, no system files, no
# network.

set -uo pipefail

PLUGIN_ID="omarchy-context.engine"
SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$PLUGIN_ID"
BIN_DIR="$HOME/.local/bin"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-context"

ASSUME_YES=0
WITH_KEYBIND=0
SECTION="right"

for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    --keybind) WITH_KEYBIND=1 ;;
    --section=*) SECTION="${arg#*=}" ;;
    -h|--help)
      cat <<USAGE
Usage: ./install.sh [--yes] [--keybind] [--section=left|center|right]

  --yes        Do not prompt
  --keybind    Add SUPER + SHIFT + C for the context switcher to
               ~/.config/hypr/bindings.lua (a backup is written first)
  --section    Where the bar indicator lands (default: right)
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

# ------------------------------------------------------- 1. detect Omarchy

step "Detecting Omarchy"
[[ $EUID -ne 0 ]] || fail "do not run this as root; the plugin installs into your own config"

if [[ -r /etc/os-release ]] && grep -q '^ID=omarchy' /etc/os-release; then
  version=$(grep '^BUILD_ID=' /etc/os-release | cut -d'"' -f2)
  ok "Omarchy ${version:-(unknown build)}"
elif [[ -n ${OMARCHY_PATH:-} ]]; then
  warn "os-release does not say omarchy, but OMARCHY_PATH is set — continuing"
else
  fail "this does not look like an Omarchy system"
fi

# ------------------------------------------------- 2. validate compatibility

step "Checking compatibility"
[[ -n ${OMARCHY_PATH:-} ]] || fail "OMARCHY_PATH is not set; run this from inside a graphical Omarchy session"
[[ -f "$OMARCHY_PATH/shell/shell.qml" ]] || fail "the Omarchy shell was not found at $OMARCHY_PATH/shell"
[[ -f "$OMARCHY_PATH/shell/services/PluginRegistry.qml" ]] \
  || fail "this Omarchy is older than the shell plugin system (Omarchy 4+ is required)"
ok "Omarchy shell plugin system present"

for tool in qs omarchy-shell python3 jq; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is required but was not found"
done
ok "quickshell, omarchy-shell, python3, jq"

# Not a hard requirement: the media action is opt-in and off after install, so a
# desktop that never turns it on never needs mpv. Worth saying now anyway --
# without it the action fails through every source and lands the user on a
# notification that points at contexts.json, which is not where the problem is.
if ! command -v mpv >/dev/null 2>&1; then
  warn "mpv was not found; a context's 'media' action will have nothing to play"
  warn "install it with: sudo pacman -S mpv mpv-mpris"
fi

if command -v hyprctl >/dev/null 2>&1 && [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
  ok "Hyprland session detected"
else
  warn "no live Hyprland session; window detection will be inactive until you log in"
fi

if ! omarchy plugin validate "$SOURCE_DIR" >/dev/null 2>&1; then
  omarchy plugin validate "$SOURCE_DIR"
  fail "the plugin manifest failed Omarchy's own validation"
fi
ok "manifest validates against the Omarchy plugin schema"

# --------------------------------------------------------- 3. install files

step "Installing the plugin"
if [[ -d $PLUGIN_DIR ]]; then
  confirm "$PLUGIN_DIR already exists. Replace the plugin files?" \
    || fail "cancelled"
  # Only the plugin's own files are removed; contexts.json and history live
  # elsewhere and are never touched by an upgrade.
  rm -rf "$PLUGIN_DIR"
fi

mkdir -p "$PLUGIN_DIR" || fail "could not create $PLUGIN_DIR"
for item in manifest.json Service.qml engine ui helpers README.md LICENSE; do
  [[ -e "$SOURCE_DIR/$item" ]] || continue
  cp -r "$SOURCE_DIR/$item" "$PLUGIN_DIR/" || fail "could not copy $item"
done

# The shell refuses to load a plugin folder containing symlinks, so make sure a
# copy from a symlinked source tree did not smuggle any in.
if link=$(find "$PLUGIN_DIR" -type l -print -quit 2>/dev/null) && [[ -n $link ]]; then
  fail "a symlink ended up inside the plugin folder: $link"
fi
ok "plugin files in $PLUGIN_DIR"

mkdir -p "$BIN_DIR"
install -m 0755 "$SOURCE_DIR/bin/omarchy-context" "$BIN_DIR/omarchy-context" \
  || fail "could not install the CLI into $BIN_DIR"
ok "CLI at $BIN_DIR/omarchy-context"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) warn "$BIN_DIR is not on your PATH; add it to use the omarchy-context command" ;;
esac

mkdir -p "$CONFIG_DIR"

# ------------------------------------------------------------- 4. enable it

step "Enabling the plugin"
omarchy-shell -q shell rescanPlugins >/dev/null 2>&1
sleep 1

if omarchy plugin list --json 2>/dev/null | jq -e --arg id "$PLUGIN_ID" \
    'any(.[]; .id == $id and (.enabled // false))' >/dev/null 2>&1; then
  ok "already enabled"
else
  if omarchy plugin enable "$PLUGIN_ID" --section "$SECTION" >/dev/null 2>&1; then
    ok "enabled, indicator placed in the $SECTION section of the bar"
  else
    warn "automatic enable failed; run: omarchy plugin enable $PLUGIN_ID --section $SECTION"
  fi
fi

omarchy-shell -q shell rescanPlugins >/dev/null 2>&1

# --------------------------------------------------------- 5. keybinding

if (( WITH_KEYBIND )); then
  step "Adding the context switcher keybinding"
  bindings="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/bindings.lua"
  if [[ ! -f $bindings ]]; then
    warn "$bindings not found; skipping"
  elif grep -q "omarchy-context" "$bindings"; then
    ok "a binding for Omarchy Context is already present"
  else
    cp "$bindings" "$bindings.bak.$(date +%s)"
    cat >> "$bindings" <<'BIND'

-- omarchy-context — open the context switcher
o.bind("SUPER + SHIFT + C", "Context switcher", "omarchy-shell shell toggle omarchy-context.engine")
BIND
    hyprctl reload >/dev/null 2>&1
    ok "SUPER + SHIFT + C opens the context switcher (previous file backed up)"
  fi
fi

# ------------------------------------------------------------ 6. health check

step "Health check"
health=""
for _ in 1 2 3 4 5 6 7 8; do
  health=$(omarchy-shell omarchy-context status 2>/dev/null)
  [[ -n $health && $health != unknown* ]] && break
  sleep 1
done

if [[ -z $health || $health == unknown* ]]; then
  warn "the plugin did not answer yet."
  warn "Run 'omarchy restart shell', then 'omarchy-context status'."
  exit 1
fi

state=$(printf '%s' "$health" | jq -r '.state // "?"')
processes=$(printf '%s' "$health" | jq -r '.probe.processes // 0')
ok "engine responding — state $state, $processes processes visible"

echo
echo "  Omarchy Context is installed."
echo
echo "    omarchy-context status      what it thinks you are doing"
echo "    omarchy-context contexts    every context and its confidence"
echo "    omarchy-context switcher    pick a context by hand"
echo "    $CONFIG_DIR/contexts.json"
echo "                                edit, disable, or add contexts"
echo
echo "  Automation is off by default. Nothing moves your windows or launches"
echo "  anything until you turn it on in the panel's Settings."
echo
