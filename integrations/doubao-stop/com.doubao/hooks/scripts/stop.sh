#!/bin/sh
# Official Stop only. The local signed helper independently verifies a signed
# Doubao Desktop ancestor. This package contains no user IDs, credentials or QA markers.
umask 077
blob=$(/usr/bin/head -c 2097153) || exit 0
[ "${#blob}" -le 2097152 ] || exit 0
field() { printf '%s' "$blob" | /usr/bin/plutil -extract "$1" raw -expect string -o - -- - 2>/dev/null; }
[ "$(field hook_event_name)" = Stop ] || exit 0
[ "$(field runtime_type)" != cloud ] || exit 0
sid=$(field session_id) || exit 0
turn=$(field turn_id) || exit 0
case "$sid" in ''|*[!0-9]*) exit 0;; esac
case "$turn" in ''|*[!A-Za-z0-9_.:-]*) exit 0;; esac
[ "${#sid}" -ge 8 ] && [ "${#sid}" -le 32 ] && [ "${#turn}" -le 128 ] || exit 0
helper="$HOME/Library/Application Support/NotiHeader/bin/nh"
[ -x "$helper" ] || exit 0
printf '{"hook_event_name":"Stop","session_id":"%s","turn_id":"%s"}' "$sid" "$turn" | "$helper" doubao-stop >/dev/null 2>&1 || :
exit 0
