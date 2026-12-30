#!/bin/bash
# test-claude-provider-switch.sh — scripts/claude-provider.sh astra|zai|anthropic|status.
# Hermetic: settings + astra launcher file in a mktemp dir, local http.server as the astra health
# endpoint, fake ZAI key. Never touches ~/.claude/settings.json.
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
source "$REPO_ROOT/scripts/qa/lib/assert.sh"
export QA_SUITE_NAME="test-claude-provider-switch"
TMP="$(mktemp -d)"
mkdir -p "$TMP/repo/scripts" "$TMP/www/health"
cp "$REPO_ROOT/scripts/claude-provider.sh" "$TMP/repo/scripts/"
echo "ZAI_API_KEY=fake-zai" > "$TMP/repo/.env"
echo ok > "$TMP/www/health/liveliness"
PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$TMP/www" >/dev/null 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null; rm -rf "$TMP"' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "http://127.0.0.1:$PORT/health/liveliness" && break; sleep 0.3; done

cat > "$TMP/astra.json" <<EOF
{"permissions": {"deny": ["WebSearch"]},
 "env": {"ANTHROPIC_BASE_URL": "http://127.0.0.1:$PORT", "ANTHROPIC_AUTH_TOKEN": "fake-astra",
         "ANTHROPIC_MODEL": "test-astra6.2", "ANTHROPIC_DEFAULT_OPUS_MODEL": "test-astra6.2",
         "ENABLE_TOOL_SEARCH": "false", "CLAUDE_CODE_EFFORT_LEVEL": "max"}}
EOF
echo '{"model": "opus", "hooks": {"Stop": []}, "env": {"KEEP_ME": "1"}}' > "$TMP/s.json"
chmod 600 "$TMP/s.json"
export CLAUDE_SETTINGS_FILE="$TMP/s.json" CLAUDE_ASTRA_SETTINGS_FILE="$TMP/astra.json"
P="$TMP/repo/scripts/claude-provider.sh"
j() { python3 -c "import json,sys;d=json.load(open(sys.argv[1]));print(eval(sys.argv[2]))" "$TMP/s.json" "$1"; }

start_test "status_anthropic_by_default"
assert_eq "current claude-code provider: anthropic" "$(bash "$P" status)"
end_test

start_test "astra_copies_launcher_env_and_denies_websearch"
bash "$P" astra >/dev/null
assert_eq "test-astra6.2|fake-astra|max|['WebSearch']|1|opus" \
  "$(j "'|'.join([d['env']['ANTHROPIC_MODEL'], d['env']['ANTHROPIC_AUTH_TOKEN'], d['env']['CLAUDE_CODE_EFFORT_LEVEL'], str(d['permissions']['deny']), d['env']['KEEP_ME'], d['model']])")"
assert_contains "$(bash "$P" status)" "astra (test-astra6.2"
assert_eq "600" "$(stat -c %a "$TMP/s.json")"
end_test

start_test "zai_removes_every_astra_key"
bash "$P" zai >/dev/null
assert_eq "glm-5.2|False|False|False|False" \
  "$(j "'|'.join([d['env']['ANTHROPIC_DEFAULT_OPUS_MODEL'], str('ANTHROPIC_MODEL' in d['env']), str('ENABLE_TOOL_SEARCH' in d['env']), str('CLAUDE_CODE_EFFORT_LEVEL' in d['env']), str('permissions' in d)])")"
assert_eq "current claude-code provider: zai" "$(bash "$P" status)"
end_test

start_test "anthropic_restores_the_original_file"
bash "$P" astra >/dev/null; bash "$P" anthropic >/dev/null
assert_eq '{"env": {"KEEP_ME": "1"}, "hooks": {"Stop": []}, "model": "opus"}' "$(j "json.dumps(d, sort_keys=True)")"
end_test

start_test "astra_refused_when_backend_down"
kill $SRV 2>/dev/null; wait $SRV 2>/dev/null
before=$(cat "$TMP/s.json")
out=$(bash "$P" astra 2>&1); rc=$?
assert_eq "1" "$rc"; assert_contains "$out" "not healthy"
assert_eq "$before" "$(cat "$TMP/s.json")"
end_test

start_test "unknown_mode_rejected"
out=$(bash "$P" bogus 2>&1); rc=$?
assert_eq "1" "$rc"; assert_contains "$out" "astra|zai|anthropic|status"
end_test
