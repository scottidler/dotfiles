#!/usr/bin/env bash
# Watch the DOIO KB16 macropad on USB. Every drop is logged to the journal; a
# drop that lasts DOWN_ALERT_SEC sends an ntfy alert, and the return sends one more.
# Added after the pad dropped at 17:21:58 PST on 2026-11-20, failed to re-enumerate
# (error -32, then -71) and stayed dead until it was replugged the next morning.
# Normal drops before that self-recovered in about 1s.
set -euo pipefail

NTFY_SEND="$(dirname "$(readlink -f "$0")")/ntfy-send"
host="$(hostname -s)"

VENDOR="d010"
PRODUCT="1601"
POLL_SEC=2
DOWN_ALERT_SEC=30

notify() {
  "${NTFY_SEND}" --title "$1" --priority "$2" --tag "$3" "$4" \
    || echo "kb16-watch: ntfy-send failed for: $1" >&2
}

pad_present() {
  local d
  for d in /sys/bus/usb/devices/*; do
    [ -r "${d}/idVendor" ] || continue
    [ "$(cat "${d}/idVendor")" = "${VENDOR}" ] && [ "$(cat "${d}/idProduct")" = "${PRODUCT}" ] && return 0
  done
  return 1
}

stamp() { date -d "@$1" '+%-I:%M:%S %p %Z'; }

# Kernel lines since the drop, so the alert says whether enumeration is failing.
kernel_tail() {
  journalctl -k --since "@$1" --no-pager -o cat 2>/dev/null \
    | grep -E 'usb [0-9-]+(\.[0-9]+)*: (USB disconnect|device descriptor|device not accepting|Device not responding)|unable to enumerate' \
    | tail -n 3 || true
}

down_since=0
alerted=0
if ! pad_present; then
  down_since=$(date +%s)
  echo "kb16-watch: pad absent at start"
fi

while sleep "${POLL_SEC}"; do
  now=$(date +%s)
  if pad_present; then
    if [ "${down_since}" -ne 0 ]; then
      gap=$(( now - down_since ))
      echo "kb16-watch: pad back after ${gap}s (down since $(stamp "${down_since}"))"
      if [ "${alerted}" -eq 1 ]; then
        notify "KB16 back on ${host}" default white_check_mark \
          "Pad reconnected after ${gap}s (down since $(stamp "${down_since}"))"
      fi
      down_since=0
      alerted=0
    fi
    continue
  fi
  if [ "${down_since}" -eq 0 ]; then
    down_since=${now}
    echo "kb16-watch: pad dropped at $(stamp "${now}")"
  fi
  if [ "${alerted}" -eq 0 ] && [ $(( now - down_since )) -ge "${DOWN_ALERT_SEC}" ]; then
    notify "KB16 down on ${host}" high warning \
      "Pad missing from USB since $(stamp "${down_since}"). Replug it. $(kernel_tail "${down_since}")"
    alerted=1
  fi
done
