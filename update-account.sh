#!/bin/bash
# Keeps an app made by create-account.sh on the same version as /Applications/Claude.app.
# The copy cannot use Claude's own updater (it is signed locally), so it is rebuilt instead.
#
# Usage:  ./update-account.sh "~/Applications/Claude Work.app"            # rebuild now if outdated
#         ./update-account.sh --install "~/Applications/Claude Work.app"  # check on every open
#
# The icon, name, identifier and session folder of the copy are kept.
# A small gate inside the copy runs the same check when it is opened from the Dock.
# A copy that is running is never touched: it updates the next time you open it.
# Env (optional): SRC=/some/Claude.app   app to copy from (default: /Applications/Claude.app)
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

SRC="${SRC:-/Applications/Claude.app}"
PB=/usr/libexec/PlistBuddy

INSTALL=0
CHECK=0
case "${1:-}" in
  --install) INSTALL=1; shift ;;
  --check) CHECK=1; shift ;;   # exit 10 if outdated; used by the gate
esac
A="${1:?Usage: $0 [--install] \"/path/to/Claude Work.app\"}"
A="${A%/}"
NAME="$(basename "$A" .app)"
E="$A/Contents/Resources/$NAME.app"
[ -f "$E/Contents/MacOS/Claude-bin" ] || { echo "$A is not an app made by create-account.sh" >&2; exit 1; }

version() { "$PB" -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist"; }
running() { ps -axo command= | grep -F "$E/Contents/MacOS/Claude" | grep -v grep >/dev/null; }
outdated() { [ -d "$SRC" ] && [ "$(version "$SRC")" != "$(version "$E")" ]; }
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
do shell script "open -n " & quoted form of (launcher & "Contents/Resources/$NAME.app") & " --args --skip-update-check"
APPLE
  osacompile -o "$w/main.scpt" "$w/l.applescript"
  cp "$w/main.scpt" "$A/Contents/Resources/Scripts/main.scpt"
  rm -rf "$w"
  codesign --force --sign - "$A"
  codesign --verify --deep "$A"
  echo "Installed: $NAME now checks for a new version every time you open it."
}

# The gate is the copy's main executable: opening it from the Dock sends an outdated copy
# through the launcher, which updates and reopens it. The previous executable stays as Claude-pin.
install_gate() {
  local m="$E/Contents/MacOS"
  [ -f "$m/Claude-pin" ] && return 0
  command -v clang >/dev/null || { echo "No clang: the Dock icon will not check for updates."; return 0; }
  local w; w="$(mktemp -d)"
  cat > "$w/gate.c" <<'C'
#include <mach-o/dyld.h>
#include <limits.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;
static void up(char *p) { char *s = strrchr(p, '/'); if (s) *s = 0; }
int main(int argc, char **argv) {
  char p[PATH_MAX]; uint32_t n = sizeof p;
  if (_NSGetExecutablePath(p, &n) != 0) return 1;
  char self[PATH_MAX]; if (!realpath(p, self)) return 1;
  char pin[PATH_MAX]; snprintf(pin, sizeof pin, "%s-pin", self);
  int skip = 0, k = 1;
  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "--skip-update-check")) skip = 1; else argv[k++] = argv[i];
  }
  argv[k] = NULL;
  if (!skip) {
    char launcher[PATH_MAX]; snprintf(launcher, sizeof launcher, "%s", self);
    for (int i = 0; i < 6; i++) up(launcher);   /* Claude, MacOS, Contents, NAME.app, Resources, Contents */
    char script[PATH_MAX]; snprintf(script, sizeof script, "%s/Contents/Resources/update-account.sh", launcher);
    char *check[] = { "/bin/bash", script, "--check", launcher, NULL };
    pid_t pid; int st = 0;
    if (access(script, R_OK) == 0 && posix_spawn(&pid, "/bin/bash", NULL, NULL, check, environ) == 0
        && waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 10) {
      if (fork() == 0) {            /* open the launcher once this process is gone */
        setsid(); sleep(1);
        execl("/usr/bin/open", "open", launcher, (char *)NULL);
        _exit(1);
      }
      return 0;
    }
  }
  argv[0] = pin;
  execv(pin, argv);
  return 1;
}
C
  clang -O1 -o "$w/gate" "$w/gate.c"
  mv "$m/Claude" "$m/Claude-pin"
  cp "$w/gate" "$m/Claude"
  rm -rf "$w"
  codesign --force --sign - "$m/Claude-pin"
  codesign --force --sign - "$E"
  codesign --force --sign - "$A"
}

update() {
  if running; then
    if outdated; then echo "$NAME is running ($(version "$E")); it will update the next time you open it."; fi
    return 0
  fi
  install_gate
  [ -d "$SRC" ] || { echo "Cannot find $SRC" >&2; return 1; }
  local new old
  new="$(version "$SRC")"; old="$(version "$E")"
  if [ "$new" = "$old" ]; then echo "$NAME is up to date ($old)."; return 0; fi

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
  if [ -f "$E/Contents/MacOS/Claude-pin" ]; then
    cp "$E/Contents/MacOS/Claude-pin" "$n/Contents/MacOS/Claude-pin"
  fi
  cp "$E/Contents/Resources/electron.icns" "$n/Contents/Resources/electron.icns"
  "$PB" -c "Set :CFBundleIdentifier $("$PB" -c 'Print :CFBundleIdentifier' "$E/Contents/Info.plist")" "$plist"
  "$PB" -c "Set :CFBundleDisplayName $NAME" "$plist" 2>/dev/null || "$PB" -c "Add :CFBundleDisplayName string $NAME" "$plist"
  "$PB" -c "Delete :CFBundleIconName" "$plist" 2>/dev/null || true

  xattr -cr "$n"
  if [ -f "$n/Contents/MacOS/Claude-pin" ]; then codesign --force --sign - "$n/Contents/MacOS/Claude-pin"; fi
  codesign --force --deep --sign - "$n"
  codesign --verify --deep "$n"

  if running; then echo "$NAME was opened meanwhile; not swapping."; return 0; fi
  mv "$E" "$w/previous.app"
  mv "$n" "$E" || { mv "$w/previous.app" "$E"; return 1; }
  codesign --force --sign - "$A"
  echo "$NAME updated to $new."
  notify "Updated to $new."
}

if [ "$CHECK" = 1 ]; then
  if outdated; then exit 10; fi
  exit 0
fi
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
