#!/bin/bash
# Keeps the Mac awake with the lid closed while any caffeinate process runs.
# Runs as root via launchd. Toggles `pmset disablesleep`.

INTERVAL=3
CONF=/usr/local/etc/caffeinate-doubleshot.conf   # written by `doubleshot battery` and `doubleshot temperature`
# Start from the current flag. A leftover 1 (a killed daemon, a crash) then counts
# as held awake, so set_state puts a Mac with a closed lid to sleep.
state=0; pmset -g | grep -qE 'SleepDisabled[[:space:]]+1' && state=1

log() { echo "$(date "+%Y-%m-%d %H:%M:%S") $*"; }   # launchd writes stdout to /var/log/caffeinate-doubleshot.log

# True when the lid is closed and macOS itself would sleep on it. Needs both keys.
# AppleClamshellState alone is also Yes in clamshell mode with an external display,
# where sleeping would turn the monitor off. AppleClamshellCausesSleep is No in that
# case, but Yes without an external display even while the lid is open.
lid_sleeps() {
  local s
  s=$(ioreg -r -k AppleClamshellState -d 4)
  grep -q '"AppleClamshellState" = Yes' <<<"$s" &&
    grep -q '"AppleClamshellCausesSleep" = Yes' <<<"$s"
}

# Reads KEY=<number> from the config, or prints the default.
# Parsed, not sourced, so the root daemon never runs code from the file.
conf_value() {
  local v
  v=$(grep -Eo "^$1=[0-9]+\$" "$CONF" 2>/dev/null | cut -d= -f2)
  echo "${v:-$2}"
}

# True when running on battery and charge is below MIN_BATTERY.
battery_low() {
  local batt pct
  batt=$(pmset -g batt)
  grep -q "'Battery Power'" <<<"$batt" || return 1
  pct=$(grep -Eo '[0-9]+%' <<<"$batt" | head -1 | tr -d %)
  [ -n "$pct" ] && [ "$pct" -lt "$MIN_BATTERY" ]
}

# True when the battery is at MAX_TEMP °C or above, on battery or power.
# BatteryData in ioreg holds it in hundredths of a degree. Newer macOS has it
# only there, older also as a top-level key. 0 turns it off.
too_hot() {
  local t
  [ "$MAX_TEMP" -gt 0 ] || return 1
  t=$(ioreg -r -k BatteryData -d 1 | grep -Eo '"Temperature" ?= ?[0-9]+' | head -1 | grep -Eo '[0-9]+$')
  [ -n "$t" ] && [ $((t / 100)) -ge "$MAX_TEMP" ]
}

set_state() {
  local prev=$state
  pmset -a disablesleep "$1"
  state="$1"
  log "disablesleep=$1"
  # If caffeinate ended while the lid is shut and nothing keeps the Mac awake
  # (no external display), sleep now instead of staying awake until the next
  # lid event. Only when sleep was disabled before: a start with the lid
  # closed (boot in clamshell mode, `doubleshot enable` over SSH) must not
  # put it to sleep.
  if [ "$1" = 0 ] && [ "$prev" = 1 ] && lid_sleeps; then
    log "lid closed, sleeping now"
    pmset sleepnow
  fi
}

cleanup() { pmset -a disablesleep 0; log "stopped, disablesleep=0"; exit 0; }
trap cleanup TERM INT HUP

log "started, disablesleep=$state"
while true; do
  MIN_BATTERY=$(conf_value MIN_BATTERY 15)
  MAX_TEMP=$(conf_value MAX_TEMP 45)
  want=0
  if pgrep -x caffeinate >/dev/null; then
    if battery_low; then
      [ "$state" = 1 ] && log "battery below ${MIN_BATTERY}%, allowing sleep"
    elif too_hot; then
      [ "$state" = 1 ] && log "battery at ${MAX_TEMP}°C or above, allowing sleep"
    else
      want=1
    fi
  fi
  [ "$want" != "$state" ] && set_state "$want"
  sleep "$INTERVAL"
done
