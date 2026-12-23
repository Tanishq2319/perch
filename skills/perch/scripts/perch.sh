#!/bin/sh
# Checks and sets up Perch. Commands:
#   perch.sh check            read-only report (makes one request to github.com for the latest version)
#   perch.sh show words|sites
#   perch.sh add words|sites "line" ["line" ...]
#   perch.sh remove words|sites "line" ["line" ...]
#   perch.sh approvals on|off  adds or removes one hook in ~/.claude/settings.json (Perch saves a backup)
# "add", "remove" and "approvals" restart Perch, which clears its clipboard history.
set -eu
APP=${PERCH_APP:-/Applications/Perch.app}
ID=${PERCH_DOMAIN:-local.perch.notch}
BIN=$APP/Contents/MacOS/Perch
SETTINGS=$HOME/.claude/settings.json

fail() { echo "perch.sh: $1" >&2; exit 1; }
row() { printf '%-5s %-22s %s\n' "$1" "$2" "$3"; }
running() { pgrep -x Perch >/dev/null 2>&1; }
get() { defaults export "$ID" - 2>/dev/null | plutil -extract "$1" raw -o - - 2>/dev/null || true; }
hooked() { grep -q 'Perch/claude-hook.sh' "$SETTINGS" 2>/dev/null; }

was=0
stop() {
  running || return 0
  was=1
  osascript -e 'quit app "Perch"' >/dev/null 2>&1 || true
  n=0; while running; do n=$((n+1)); [ $n -lt 25 ] || fail "Perch didn't quit. Quit it from its menu, then try again."; sleep 0.2; done
}
start() { [ $was = 0 ] || open "$APP"; }

check() {
  arch=$(uname -m); os=$(sw_vers -productVersion)
  [ "$arch" = arm64 ] && row ok chip "Apple silicon" || row FIX chip "$arch: Perch needs Apple silicon"
  [ "${os%%.*}" -ge 26 ] && row ok macOS "$os" || row FIX macOS "$os: Perch needs macOS 26 or later"
  notch=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSScreen.screens.js.some(s => s.safeAreaInsets.top > 0)' 2>/dev/null || echo unknown)
  [ "$notch" = true ] && row ok notch found || row look notch "none found on a connected screen (normal if the lid is closed)"

  if [ -x "$BIN" ]; then
    v=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
    new=$(curl -fsS -m 10 -o /dev/null -w '%{redirect_url}' https://github.com/Tanishq2319/perch/releases/latest 2>/dev/null | sed -n 's|.*/tag/v||p' || true)
    if [ -z "$new" ]; then row look version "$v (couldn't check for a newer one)"
    elif [ "$v" = "$new" ]; then row ok version "$v, the latest"
    else row look version "$v here, $new is the latest release"; fi
    codesign --verify --deep --strict "$APP" 2>/dev/null && row ok "app files" intact || row FIX "app files" "damaged: install again"
    running && row ok running yes || row FIX running "no: open $APP"
  else row FIX installed "not in $APP"; fi

  cc=; for p in "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do [ -x "$p" ] && { cc=$p; break; }; done
  [ -n "$cc" ] && row ok "Claude Code" "$cc" || row look "Claude Code" "not where Perch looks. Without it, Claude features need an API key in Settings"
  hooked && row ok "notch approvals" on || row look "notch approvals" "off (optional)"

  fn=$(defaults read com.apple.HIToolbox AppleFnUsageType 2>/dev/null || echo unset)
  [ "$fn" = 0 ] && row ok "fn key" "does nothing else" || row look "fn key" "may also open something else. Keyboard settings: set 'Press globe key to' to Do Nothing"
  row look Accessibility "can't be read from here. Ask the user whether Perch is on in Privacy & Security"
  row info "words to spell" "$(get words | grep -c . || true)"
  row info "websites watched" "$(get sites | grep -c . || true)"
}

list() { case "${1:-}" in words|sites) ;; *) fail "say words or sites";; esac; }

change() { # add|remove, key, lines...
  how=$1; key=${2:-}; list "$key"; shift 2; [ $# -gt 0 ] || fail "nothing to $how"
  old=$(get "$key"); new=$old
  for line in "$@"; do
    [ -n "$line" ] || continue
    if [ "$how" = remove ]; then new=$(printf '%s\n' "$new" | grep -Fvx -- "$line" || true)
    elif ! printf '%s\n' "$new" | grep -Fqx -- "$line"; then new=$(printf '%s\n%s' "$new" "$line" | sed '/^$/d'); fi
  done
  if [ "$new" = "$old" ]; then echo "No change."; return; fi
  stop; defaults write "$ID" "$key" -string "$new"; start
  echo "$key is now:"; get "$key"
}

approvals() {
  case "${1:-}" in on|off) ;; *) fail "say on or off";; esac
  [ -x "$BIN" ] || fail "Perch isn't installed."
  [ -f "$SETTINGS" ] || fail "no $SETTINGS yet. Open Claude Code once and change any setting, then try again."
  stop; r=0; "$BIN" --claude-hook "$1" || r=$?; start; exit $r
}

case "${1:-}" in
  check) check;;
  show) list "${2:-}"; get "$2";;
  add|remove) change "$@";;
  approvals) approvals "${2:-}";;
  *) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 2;;
esac
