#!/bin/bash
# Keeps an app made by create-account.sh on the same version as /Applications/Claude.app.
# The copy cannot use Claude's own updater (it is signed locally), so it is rebuilt instead.
#
# Usage:  ./update-account.sh "~/Applications/Claude Work.app"            # rebuild now if outdated
#         ./update-account.sh --install "~/Applications/Claude Work.app"  # check on every open
#
# The icon, name, identifier and session folder of the copy are kept.
# A copy that is running is never touched: it updates the next time you open it.
# Env (optional): SRC=/some/Claude.app   app to copy from (default: /Applications/Claude.app)
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

SRC="${SRC:-/Applications/Claude.app}"
PB=/usr/libexec/PlistBuddy

INSTALL=0
if [ "${1:-}" = "--install" ]; then INSTALL=1; shift; fi
A="${1:?Usage: $0 [--install] \"/path/to/Claude Work.app\"}"
A="${A%/}"
NAME="$(basename "$A" .app)"
E="$A/Contents/Resources/$NAME.app"
[ -f "$E/Contents/MacOS/Claude-bin" ] || { echo "$A is not an app made by create-account.sh" >&2; exit 1; }

version() { "$PB" -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist"; }
running() { ps -axo command= | grep -F "$E/Contents/MacOS/Claude" | grep -v grep >/dev/null; }
notify() { osascript -e "display notification \"$1\" with title \"$NAME\"" >/dev/null 2>&1 || true; }

install_launcher() {
  local w; w="$(mktemp -d)"
  local me; me="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  [ "$me" -ef "$A/Contents/Resources/update-account.sh" ] || cp "$me" "$A/Contents/Resources/update-account.sh"
  chmod +x "$A/Contents/Resources/update-account.sh"
  cat > "$w/l.applescript" <<APPLE
set launcher to POSIX path of (path to me)
try
  do shell script "/bin/bash " & quoted form of (launcher & "Contents/Resources/update-account.sh") & " " & quoted form of launcher
end try
do shell script "open -n " & quoted form of (launcher & "Contents/Resources/$NAME.app")
APPLE
  osacompile -o "$w/main.scpt" "$w/l.applescript"
  cp "$w/main.scpt" "$A/Contents/Resources/Scripts/main.scpt"
  rm -rf "$w"
  codesign --force --sign - "$A"
  codesign --verify --deep "$A"
  echo "Installed: $NAME now checks for a new version every time you open it."
}

update() {
  [ -d "$SRC" ] || { echo "Cannot find $SRC" >&2; return 1; }
  local new old
  new="$(version "$SRC")"; old="$(version "$E")"
  if [ "$new" = "$old" ]; then echo "$NAME is up to date ($old)."; return 0; fi
  if running; then echo "$NAME is running ($old); it will update the next time you open it."; return 0; fi

  # Work next to the app (same volume) and swap only once the new copy is verified.
  local w; w="$(mktemp -d "$(dirname "$A")/.claude-update.XXXXXX")"
  trap "rm -rf $(printf '%q' "$w")" EXIT
  local n="$w/$NAME.app"

  echo "Updating $NAME: $old -> $new"
  notify "Updating $old to $new. It opens when it is done."
  ditto "$SRC" "$n"

  local plist="$n/Contents/Info.plist"
  mv "$n/Contents/MacOS/Claude" "$n/Contents/MacOS/Claude-bin"
  cp "$E/Contents/MacOS/Claude" "$n/Contents/MacOS/Claude"          # keeps the pinned session folder
  cp "$E/Contents/Resources/electron.icns" "$n/Contents/Resources/electron.icns"
  "$PB" -c "Set :CFBundleIdentifier $("$PB" -c 'Print :CFBundleIdentifier' "$E/Contents/Info.plist")" "$plist"
  "$PB" -c "Set :CFBundleDisplayName $NAME" "$plist" 2>/dev/null || "$PB" -c "Add :CFBundleDisplayName string $NAME" "$plist"
  "$PB" -c "Delete :CFBundleIconName" "$plist" 2>/dev/null || true

  xattr -cr "$n"
  codesign --force --deep --sign - "$n"
  codesign --verify --deep "$n"

  if running; then echo "$NAME was opened meanwhile; not swapping."; return 0; fi
  mv "$E" "$w/previous.app"
  mv "$n" "$E" || { mv "$w/previous.app" "$E"; return 1; }
  codesign --force --sign - "$A"
  echo "$NAME updated to $new."
  notify "Updated to $new."
}

if [ "$INSTALL" = 1 ]; then install_launcher; fi

# One update at a time, even if the app is opened twice in a row.
LOCK="${TMPDIR:-/tmp}/claude-update-$(printf '%s' "$A" | cksum | cut -d' ' -f1).lock"
find "$LOCK" -maxdepth 0 -mmin +30 -exec rmdir {} \; 2>/dev/null || true
if ! mkdir "$LOCK" 2>/dev/null; then echo "An update of $NAME is already running."; exit 0; fi
STATUS=0
( update ) || STATUS=$?
rmdir "$LOCK"
[ "$STATUS" = 0 ] || notify "The update failed; opening the current version."
exit "$STATUS"
