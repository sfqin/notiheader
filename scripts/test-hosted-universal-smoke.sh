#!/usr/bin/env bash
# Only run on a disposable GitHub-hosted VM, never against a real user's installation.
set -euo pipefail
test "${GITHUB_ACTIONS:-}" = true
test "${RUNNER_ENVIRONMENT:-}" = github-hosted
bundle="$(cd "${1:?app bundle required}" && pwd -P)"
arch="${2:?expected native architecture required}"
test "$(uname -m)" = "$arch"
test "$(basename "$bundle")" = NotiHeader.app
profile="$HOME/Library/Application Support/NotiHeader"
test ! -e "$profile"
app="$bundle/Contents/MacOS/NotiHeader"
nh="$bundle/Contents/MacOS/nh"
test -x "$app" && test -x "$nh"
work="$(mktemp -d)"
pid=
cleanup() {
  if [[ -n "$pid" ]]; then kill -TERM "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
umask 077
mkdir -p "$profile"
# Disable updates, tool configuration, and other external effects during runtime smoke.
printf '%s\n' '{"hooksAutoInstalled":true,"autoCheckUpdates":false,"soundEnabled":false}' >"$profile/config.json"
if launchctl print "gui/$(id -u)" >/dev/null 2>&1; then echo 'GUI login domain is present (not a visual test)'; else echo 'No GUI login launchd domain detected'; fi
launch_native() {
  /usr/bin/arch "-$arch" "$app" >"$work/app-console" 2>&1 &
  pid=$!
  for ((i=0; i<60; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      echo 'App exited before health readiness'
      sed -n '1,24p' "$work/app-console"
      return 1
    fi
    if "$nh" health && test -s "$profile/port" && grep -Fq 'NotiHeader.app started' "$profile/notiheader.log" 2>/dev/null; then
      command="$(ps -p "$pid" -o comm=)"
      test "$command" = "$app"
      test -x "$profile/bin/nh"
      cmp "$profile/bin/nh" "$nh"
      printf 'Native app healthy: arch=%s pid=%s build=%s HTTP 200 via bundled nh, auto-copied helper identical\n' "$arch" "$pid" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$bundle/Contents/Info.plist")"
      return
    fi
    sleep 0.5
  done
  echo 'App did not become ready'
  sed -n '1,24p' "$work/app-console"
  return 1
}
launch_native
old_pid="$pid"
# Use authentic transport/code paths but no live third-party account; samples are synthetic.
"$nh" notify --agent shell --kind completed --message 'Universal CI transport fixture'
out="$("$nh" usage --agent shell --model qa-mock --input 11 --output 7 --id universal-ci-001)"
printf '%s\n' "$out"
grep -Fq '已上报用量:' <<<"$out"
seen=0
for ((i=0; i<20; i++)); do
  row="$(sqlite3 "$profile/usage.sqlite" "SELECT COUNT(*) FROM usage WHERE id='universal-ci-001';")"
  if [[ "$row" == '1' ]]; then seen=1; break; fi
  sleep 0.2
done
test "$seen" = 1
echo 'Synthetic reminder accepted via authenticated real IPC; synthetic usage persisted by the running app (not a visual or live agent event).'
grep -F 'NotiHeader per-target snapshot' "$profile/notiheader.log" | tail -1
echo 'Old-OS nil-permission/navigation fallback is covered by Swift routing unit tests; no real third-party targets or permission UI are assumed.'
kill -TERM "$pid"
wait "$pid" || true
pid=
! "$nh" health
launch_native
test "$pid" != "$old_pid"
test "$(sqlite3 "$profile/usage.sqlite" "SELECT COUNT(*) FROM usage WHERE id='universal-ci-001';")" = 1
echo 'Restart from the same app bundle passed (SIGTERM exit, previous health endpoint closed, different PID healthy, stored record retained).'
