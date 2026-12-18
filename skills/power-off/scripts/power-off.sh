#!/bin/sh
# Power off (or suspend) this machine. Linux, macOS, WSL (acts on the Windows host), Git Bash/MSYS/Cygwin.
# Usage: power-off.sh [--sleep] [--dry-run]   (--sleep suspends instead of powering off; --dry-run only prints the command)
# If powering off fails, it retries once, then suspends instead.
# Waits 5s first so the calling agent can finish its reply; Ctrl+C or killing it cancels.
# macOS power off: one open app (a terminal with a running job, a document with a save prompt, the agent's own host app)
# silently cancels the shutdown, so the script first detaches from the agent (it outlives the agent's app), waits 15s,
# asks every open app to quit, then stops the ones still open (TERM, then KILL), then shuts down. Log:
# ~/Library/Logs/power-off.log.
set -u
dry=0; mode=off; child=0
for a in "$@"; do
  case "$a" in
    --dry-run) dry=1 ;;
    --sleep) mode=sleep ;;
    --detached) child=1 ;;
    *) echo "power-off: unknown option: $a" >&2; exit 2 ;;
  esac
done

case "$(uname -s)" in
  Darwin) os=macos ;;
  MINGW*|MSYS*|CYGWIN*) os=windows ;;
  Linux)
    if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2>/dev/null; then os=wsl; else os=linux; fi ;;
  *) echo "power-off: unsupported OS: $(uname -s)" >&2; exit 2 ;;
esac

sleep_cmd() {
  case "$os" in
    linux) set -- systemctl suspend ;;
    macos) set -- pmset sleepnow ;;
    *)     set -- rundll32.exe powrprof.dll,SetSuspendState 0,1,0 ;;
  esac
  echo "$*"
}

off_cmd() {
  case "$os" in
    linux)
      if command -v systemctl >/dev/null 2>&1; then echo "systemctl poweroff"; else echo "poweroff"; fi ;;
    macos) echo "osascript -e 'tell app \"System Events\" to shut down'" ;;
    *)
      # WSL and Git Bash call the Windows executables; doubled slashes stop MSYS rewriting them into paths.
      exe=shutdown.exe
      if [ "$os" = wsl ]; then
        command -v "$exe" >/dev/null 2>&1 || exe=/mnt/c/Windows/System32/shutdown.exe
        echo "$exe /s /t 0"
      else
        echo "$exe //s //t 0"
      fi ;;
  esac
}

sleep_line=$(sleep_cmd)
if [ "$mode" = sleep ]; then cmd=$sleep_line; else cmd=$(off_cmd); fi

# --- macOS: quit the open apps before shutting down -------------------------------------------------------------------
# Regular apps (the ones in the Dock), one "pid<TAB>bundle id<TAB>name" per line. Finder is left alone.
mac_apps() {
  osascript -l JavaScript -e 'ObjC.import("AppKit"); var a = $.NSWorkspace.sharedWorkspace.runningApplications, out = [];
for (var i = 0; i < a.count; i++) { var x = a.objectAtIndex(i);
  if (x.activationPolicy == 0) out.push(x.processIdentifier + "\t" + ObjC.unwrap(x.bundleIdentifier) + "\t" + ObjC.unwrap(x.localizedName)); }
out.join("\n")' 2>/dev/null | grep -v "	com.apple.finder	"
}
# Apps an agent runs in. Asking them to quit can show a "terminate running processes?" prompt, so they get TERM instead,
# after the others have had their chance to quit and save.
HOSTS='com.anthropic.claudefordesktop|com.apple.Terminal|com.googlecode.iterm2|com.mitchellh.ghostty|dev.warp.Warp-Stable|com.microsoft.VSCode|com.todesktop.230313mzl4w4u92|dev.zed.Zed|com.jetbrains.'
mac_quit_apps() {
  echo "power-off: open apps:"; mac_apps | sed 's/^/  /'
  mac_apps | grep -Ev "	($HOSTS)" | while IFS='	' read -r pid bid name; do
    echo "power-off: asking $name to quit"
    osascript -e 'with timeout of 10 seconds' -e "tell application id \"$bid\" to quit" -e 'end timeout' >/dev/null 2>&1 &
  done
  sleep 12
  mac_apps | while IFS='	' read -r pid bid name; do echo "power-off: stopping $name ($pid)"; kill -TERM "$pid" 2>/dev/null; done
  sleep 8
  mac_apps | while IFS='	' read -r pid bid name; do echo "power-off: killing $name ($pid)"; kill -KILL "$pid" 2>/dev/null; done
  sleep 3
}

echo "power-off: detected $os ($mode); command: $cmd"
[ "$mode" = off ] && echo "power-off: if it fails twice, falls back to: $sleep_line"
if [ "$os" = macos ] && [ "$mode" = off ]; then
  if [ "$dry" = 1 ]; then
    echo "power-off: would quit these apps first (agent hosts last, with TERM):"; mac_apps | sed 's/^/  /'
    exit 0
  fi
  if [ "$child" = 0 ]; then
    # Detach into a new session so quitting the agent's app (and its process group) does not stop the script.
    log="$HOME/Library/Logs/power-off.log"
    mkdir -p "$(dirname "$log")"
    nohup perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' sh "$0" "$@" --detached >"$log" 2>&1 </dev/null &
    echo "power-off: detached (pid $!); powering off in about 40s; log: $log. To cancel: kill $!"
    exit 0
  fi
  trap '' HUP
  sleep 15
  mac_quit_apps
else
  [ "$dry" = 1 ] && exit 0
  sleep 5
fi
# shellcheck disable=SC2086  # commands are simple space-separated words, except the macOS one run via eval
if [ "$mode" = sleep ]; then eval "$cmd"; exit $?; fi
if eval "$cmd"; then exit 0; fi
echo "power-off: power off failed; retrying once" >&2
sleep 2
if eval "$cmd"; then exit 0; fi
echo "power-off: power off failed again; sleeping instead: $sleep_line" >&2
eval "$sleep_line"
