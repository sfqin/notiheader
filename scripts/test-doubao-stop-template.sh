#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
hook="$root/integrations/doubao-stop/com.doubao/hooks/scripts/stop.sh"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
export HOME="$fixture/home" FIXTURE_DIR="$fixture"
mkdir -p "$HOME/Library/Application Support/NotiHeader/bin"
cat > "$HOME/Library/Application Support/NotiHeader/bin/nh" <<'STUB'
#!/bin/sh
[ "$1" = doubao-stop ] || exit 2
/bin/cat > "$FIXTURE_DIR/projected"
STUB
chmod 700 "$HOME/Library/Application Support/NotiHeader/bin/nh"
run() {
    rm -f "$fixture/projected"
    printf '%s' "$1" | /bin/sh "$hook" > "$fixture/stdout"
    test ! -s "$fixture/stdout"
}
run '{"hook_event_name":"Stop","session_id":"12345678","turn_id":"sample-1","last_assistant_message":"must not leave the hook"}'
test "$(cat "$fixture/projected")" = '{"hook_event_name":"Stop","session_id":"12345678","turn_id":"sample-1"}'
run '{"hook_event_name":"Stop","runtime_type":"local","session_id":"12345678","turn_id":"sample:2"}'
test "$(cat "$fixture/projected")" = '{"hook_event_name":"Stop","session_id":"12345678","turn_id":"sample:2"}'
for input in \
    '{"hook_event_name":"PostToolUse","session_id":"12345678","turn_id":"sample-1"}' \
    '{"hook_event_name":"Stop","runtime_type":"cloud","session_id":"12345678","turn_id":"sample-1"}' \
    '{"hook_event_name":"Stop","session_id":"12345678"}' \
    '{"hook_event_name":"Stop","session_id":"123","turn_id":"sample-1"}' \
    '{"hook_event_name":"Stop","session_id":"12345678","turn_id":"invalid turn"}' \
    'not json'; do
    run "$input"
    test ! -e "$fixture/projected"
done
echo "PASS: 8 hook projection and rejection checks (isolated mock helper)"
