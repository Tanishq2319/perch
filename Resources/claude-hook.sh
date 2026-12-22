#!/bin/sh
# Hands a Claude Code permission request to Perch and prints the answer given in the notch.
# The terminal prompt stays usable throughout. Printing nothing leaves the decision to it.
D="$HOME/Library/Application Support/Perch/approvals"
kill -0 "$(cat "$D/app.pid" 2>/dev/null)" 2>/dev/null || exit 0
umask 077
F="$D/$$-$(date +%s)"
trap 'rm -f "$F.tmp" "$F.json" "$F.answer"' EXIT
trap 'exit 0' TERM INT HUP
cat > "$F.tmp"
# These two need more than yes or no.
case "$(/usr/bin/jq -r .tool_name "$F.tmp" 2>/dev/null)" in AskUserQuestion|ExitPlanMode|"") exit 0;; esac
mv "$F.tmp" "$F.json"
i=0
while [ $i -lt 2800 ] && [ -f "$F.json" ]; do
  if [ -f "$F.answer" ]; then cat "$F.answer"; exit 0; fi
  sleep 0.2; i=$((i+1))
done
