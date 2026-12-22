#!/bin/sh
# Installs or updates Perch from the latest GitHub release:
#   curl -fsSL https://raw.githubusercontent.com/Tanishq2319/perch/main/install.sh | sh
set -eu
main() {
  fail() { echo "Perch: $1" >&2; exit 1; }
  [ "$(uname -s)" = Darwin ] || fail "this is a Mac app."
  [ "$(uname -m)" = arm64 ] || fail "needs a Mac with Apple silicon."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ] || fail "needs macOS 26 or later."
  url=${PERCH_URL:-https://github.com/Tanishq2319/perch/releases/latest/download}
  dest=${PERCH_DIR:-/Applications}
  [ -w "$dest" ] || fail "can't write to $dest. Use an administrator account."
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  # Gives up on a stalled connection and tries again, instead of hanging.
  get() { curl -fL --connect-timeout 20 --speed-limit 1 --speed-time 30 --retry 4 --retry-all-errors "$@"; }
  echo "Downloading Perch..."
  get -# "$url/Perch.zip" -o "$tmp/Perch.zip" || fail "download failed."
  get -sS "$url/SHA256SUMS.txt" -o "$tmp/sums" || fail "download failed."
  (cd "$tmp" && grep ' Perch.zip$' sums | shasum -a 256 -c - >/dev/null) || fail "the download is damaged. Try again."
  ditto -x -k "$tmp/Perch.zip" "$tmp/app"
  codesign --verify --deep --strict "$tmp/app/Perch.app" || fail "the app is damaged. Try again."
  if [ -z "${PERCH_DIR:-}" ]; then pkill -x Perch 2>/dev/null && sleep 1 || true; fi
  rm -rf "$dest/Perch.app"
  ditto "$tmp/app/Perch.app" "$dest/Perch.app"
  echo "Installed in $dest."
  if [ -z "${PERCH_DIR:-}" ]; then open "$dest/Perch.app"; echo "Perch is running. Move the pointer to the notch."; fi
}
main
