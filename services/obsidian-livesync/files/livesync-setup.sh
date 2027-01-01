#!/bin/sh
set -eu

settings=/data/.livesync/settings.json

if [ ! -f "$settings" ]; then
  { cat /secrets/setup-passphrase; echo; } | livesync-cli --vault /vault setup "$(cat /secrets/setup-uri)"
  node -e '
    const fs = require("fs");
    const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    s.liveSync = true;
    fs.writeFileSync(process.argv[1], JSON.stringify(s, null, 2));
  ' "$settings"
fi

if [ ! -f /data/.livesync/reconstruction.json ]; then
  remote=$(livesync-cli --vault /vault remote-ls 2>/dev/null | awk -F '\t' '$3 == "active" { print $1 }')
  [ -n "$remote" ]
  uri=$(node -e '
    const e = encodeURIComponent;
    console.log(`sls+http://${e(process.env.COUCHDB_USER)}:${e(process.env.COUCHDB_PASSWORD)}@couchdb:5984/?db=obsidian`);
  ')
  livesync-cli --vault /vault remote-set "$remote" "$uri"
fi

if [ ! -f /data/.livesync/fetched ] || [ -f /data/.livesync/reconstruction.json ]; then
  livesync-cli --vault /vault fetch-fast --force
  touch /data/.livesync/fetched
fi
