#!/bin/bash
#
# Run every Omarchy Context test suite.
#
#   ./tests/run.sh          engine + probe + privacy audit
#   ./tests/run.sh --live   also exercise the installed plugin over IPC

set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

failed=0
section() { printf '\n\033[1m%s\033[0m\n' "$*"; }
check()   { printf '    \033[32m✓\033[0m %s\n' "$*"; }
broken()  { printf '    \033[31m✗\033[0m %s\n' "$*"; failed=1; }

command -v node >/dev/null 2>&1 || { echo "node is required to run the tests" >&2; exit 1; }

section "Engine"
node tests/engine.test.js || failed=1

section "Probe"
node tests/probe.test.js || failed=1

# ---------------------------------------------------------------- privacy
#
# The plugin's central promise is that it is local-first. That is worth
# checking mechanically rather than trusting, so this greps the whole shipped
# source for anything that could reach the network or read something it has no
# business reading.

section "Privacy audit"
shipped=(manifest.json Service.qml engine ui helpers bin music)

if matches=$(grep -rInE 'https?://[a-zA-Z]|XMLHttpRequest|WebSocket|fetch\(|curl |wget |nc -|urllib|requests\.(get|post)' \
    "${shipped[@]}" 2>/dev/null | grep -vE '^\S+:\s*(//|#|\*)' | grep -v 'openUrl' | grep -v 'https?:\\/\\/'); then
  if [[ -n $matches ]]; then
    broken "possible network access found:"
    printf '      %s\n' "$matches"
  else
    check "no network access in the shipped source"
  fi
else
  check "no network access in the shipped source"
fi

# Browser profile artifacts, key material, raw audio, and screen capture: the
# specific things this plugin promises never to touch.
for pattern in 'cookies\.sqlite' 'places\.sqlite' 'Login Data' 'Default/History' \
               '\.mozilla/' 'google-chrome/' '\.ssh/' 'id_rsa' '/dev/snd' \
               'parec' 'grim ' 'wf-recorder' 'wl-paste'; do
  if grep -rIn "$pattern" "${shipped[@]}" >/dev/null 2>&1; then
    broken "the source references '$pattern', which it should not read"
  fi
done
check "no browser history, ssh keys, audio capture, or screenshots referenced"

if grep -rIn 'sudo\|pkexec\|doas ' "${shipped[@]}" >/dev/null 2>&1; then
  broken "the source escalates privileges"
else
  check "no privilege escalation anywhere in the plugin"
fi

# Every command the plugin can run must be a fixed argument vector, never a
# string assembled from configuration.
if grep -rIn 'execDetached(\[' Service.qml >/dev/null 2>&1 \
  && ! grep -rIn 'execDetached("' Service.qml >/dev/null 2>&1; then
  check "actions execute fixed argument vectors, never a shell string"
else
  broken "an action builds a shell string"
fi

# ------------------------------------------------------------------ manifest

section "Manifest"
if command -v omarchy >/dev/null 2>&1; then
  if omarchy plugin validate . >/dev/null 2>&1; then
    check "validates against Omarchy's own plugin schema"
  else
    broken "omarchy plugin validate rejected the plugin"
    omarchy plugin validate .
  fi
else
  printf '    \033[33m!\033[0m omarchy not on PATH; skipping manifest validation\n'
fi

# ---------------------------------------------------------------------- live

if [[ ${1:-} == "--live" ]]; then
  section "Live plugin"
  if ! command -v omarchy-shell >/dev/null 2>&1; then
    broken "omarchy-shell not found"
  else
    status=$(omarchy-shell omarchy-context status 2>/dev/null)
    if [[ -z $status || $status == unknown* ]]; then
      broken "the plugin did not answer over IPC (is it enabled?)"
    else
      check "status responds"
      state=$(printf '%s' "$status" | jq -r '.state')
      [[ -n $state && $state != null ]] && check "engine state: $state" || broken "no engine state"
      count=$(printf '%s' "$status" | jq -r '.results | length')
      (( count > 0 )) && check "$count contexts scored" || broken "no contexts scored"
      [[ $(omarchy-shell omarchy-context contexts | jq -r '.contexts | length') -gt 0 ]] \
        && check "context catalogue readable" || broken "context catalogue empty"
      omarchy-shell omarchy-context refresh >/dev/null && check "detection pass forced"
      automation=$(printf '%s' "$status" | jq -r '[.automation | to_entries[] | select(.value == true)] | length')
      (( automation == 0 )) && check "automation is off by default" \
        || printf '    \033[33m!\033[0m %s automation toggles are on\n' "$automation"
    fi
  fi
fi

if (( failed )); then
  printf '\n\033[31mFAILED\033[0m\n\n'; exit 1
fi
printf '\n\033[32mAll suites passed\033[0m\n\n'
