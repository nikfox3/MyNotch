#!/bin/sh
# MyNotch hook: appends "event, time, session id, folder" to events.log. Never prints or blocks.
d="$HOME/Library/Application Support/MyNotch"
input=$(cat)
sid=$(printf '%s' "$input" | grep -o '"session_id":"[^"]*"' | head -1 | cut -d'"' -f4)
cwd=$(printf '%s' "$input" | grep -o '"cwd":"[^"]*"' | head -1 | cut -d'"' -f4)
printf '%s\t%s\t%s\t%s\n' "$1" "$(date +%s)" "$sid" "$cwd" >> "$d/events.log"
exit 0
