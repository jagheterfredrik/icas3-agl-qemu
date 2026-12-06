#!/bin/sh
# QEMU: keep rsi-mockup's Time service (rsi-mockup.list) at the current time.
# On the car another ECU serves it, and the HMI's clock shows only what it
# pushes, so this posts the time whenever the minute changes. The guest has
# no RTC: hmi-prework.sh sets the clock from run.sh's qemu.epoch=, and
# qemu.tz= is the host's UTC offset in minutes.
TZM="$(sed -n 's/.*qemu\.tz=\(-\{0,1\}[0-9]*\).*/\1/p' /proc/cmdline)"
TZM="${TZM:-0}"

get() {  # get <path>: the element list of a resource, one element per line
  curl -s -g "http://[::1]:$1" | sed 's/},{/}\n{/g'
}
id() {  # id <path> <pattern>: id of the first element matching pattern
  get "$1" | grep "$2" | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' | head -n 1
}
post() {  # post <resource>/<id> <json>
  curl -s -g -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
    -d "$2" "http://[::1]:$P/Time/$1"
}

until P="$(get '80/?$fields=port&name=Time' | sed -n 's/.*"port" *: *"\{0,1\}\([0-9]*\).*/\1/p' | head -n 1)"; [ -n "$P" ]; do sleep 1; done
CT="$(id "$P/Time/times/" '"CustomerTime"')"
UTC="$(id "$P/Time/times/" '"UTC"')"
TS="$(id "$P/Time/timeSettings/" '"id"')"
[ -n "$TS" ] && post "timeSettings/$TS" "{\"timeZoneOffset\":$TZM,\"dstActive\":false}" >/dev/null
LAST=
while :; do
  NOW="$(date +%s)"
  U="$(date -u -d "@$NOW" '+%Y-%m-%d %H:%M')"
  if [ "$U" != "$LAST" ]; then
    L="$(date -u -d "@$((NOW + TZM * 60))" '+%Y-%m-%d %H:%M')"
    [ -n "$CT" ] && post "times/$CT" "{\"date\":\"${L% *}\",\"time\":\"${L#* }:00\",\"unix\":$NOW}" >/dev/null
    [ -n "$UTC" ] && post "times/$UTC" "{\"date\":\"${U% *}\",\"time\":\"${U#* }:00Z\",\"unix\":$NOW}" >/dev/null
    LAST="$U"
  fi
  sleep 1
done
