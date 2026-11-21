#!/usr/bin/env bash
# Writes an appcast.xml to stdout: the new item first, then the items already in the previous appcast (if there is one).
#   scripts/appcast.sh previous/appcast.xml dist/appcast-item.xml > dist/appcast.xml
set -euo pipefail
PREVIOUS="${1:-}"
ITEM="${2:?usage: appcast.sh <previous appcast or empty> <new item xml>}"

cat <<'HEAD'
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>forkhand</title>
HEAD
cat "$ITEM"
if [ -n "$PREVIOUS" ] && [ -f "$PREVIOUS" ]; then
  # Everything between the first <item> and the last </item> of the old feed.
  awk '/<item>/ { on = 1 } on { print } /<\/item>/ { on = 0 }' "$PREVIOUS"
fi
cat <<'TAIL'
  </channel>
</rss>
TAIL
