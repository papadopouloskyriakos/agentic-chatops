#!/usr/bin/env bash
# claude-provider.sh — flip which backend plain Claude Code
# uses, the easy way. ONE switch: it edits the env block of ~/.claude/settings.json, which Claude
# Code reads as its base environment for EVERY invocation of the `claude` binary (no per-script wiring).
# That file is shared by every Claude Code session on this host, all projects, not only the gateway.
#
#   scripts/claude-provider.sh astra      -> Azure gpt-6.2-astra (Azure credit) via litellm-astra   [host-wide override; do NOT use for gateway routing]
#   scripts/claude-provider.sh zai        -> Z.ai GLM (glm-5.2=opus, glm-4.7=sonnet/haiku)
#   scripts/claude-provider.sh anthropic  -> Anthropic (Max subscription OAuth)                     [revert]
#   scripts/claude-provider.sh status     -> show current
#
# astra: the env block is copied from ~/.config/claude-astra/settings.json, the same file the
# `claude-astra` launcher uses, so the launcher and this switch can never drift apart. The backend is
# the dedicated LiteLLM container on nllitellm01:4001 (not the shared :4000 one: LiteLLM 1.85
# hides cached tokens, drops effort and forces optional tool fields). It has a $333/day Azure budget
# for ALL sessions together; when it is spent, every Claude Code call on this host fails until the
# next day or `claude-provider.sh anthropic`.
#
# Why settings.json and not a sentinel: Claude Code is invoked from MANY sites (Runner dispatch,
# agent_as_tool, mr-review, parallel-dev, interactive). settings.json env applies to all of them at
# once, so flipping it flips the whole estate uniformly. `anthropic` restores the original block.
# Pure-API eval components (RAGAS/judge/frontier) are unaffected — they call REST directly via LiteLLM.
set -u
S="${CLAUDE_SETTINGS_FILE:-/home/app-user/.claude/settings.json}"
ASTRA="${CLAUDE_ASTRA_SETTINGS_FILE:-/home/app-user/.config/claude-astra/settings.json}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ZK=$(grep -m1 '^ZAI_API_KEY=' "$REPO/.env" 2>/dev/null | cut -d= -f2-)

apply_block() {  # $1 = astra | zai | anthropic
  python3 - "$S" "$1" "$ZK" "$ASTRA" <<'PY'
import json, os, sys, tempfile
s, mode, zk, astra_file = sys.argv[1:5]
d = {}
try: d = json.load(open(s))
except Exception: d = {}
astra = {}
try: astra = json.load(open(astra_file))
except Exception: astra = {}
astra_env = astra.get("env") or {}
astra_deny = (astra.get("permissions") or {}).get("deny") or []
env = d.get("env") or {}
# strip every key this script owns (any mode), so a switch never leaves another provider's keys behind
owned = {"ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_MODEL",
         "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL",
         "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_FABLE_MODEL",
         "CLAUDE_CODE_SUBAGENT_MODEL"} | set(astra_env)
for k in owned:
    env.pop(k, None)
perms = d.get("permissions") or {}
deny = [x for x in (perms.get("deny") or []) if x not in astra_deny]
if mode == "astra":
    env.update(astra_env)
    deny += astra_deny          # e.g. WebSearch: the Azure backend has no Anthropic server-side search
elif mode == "zai":
    env["ANTHROPIC_BASE_URL"] = "https://api.z.ai/api/anthropic"
    env["ANTHROPIC_AUTH_TOKEN"] = zk
    env["ANTHROPIC_DEFAULT_OPUS_MODEL"] = "glm-5.2"
    env["ANTHROPIC_DEFAULT_SONNET_MODEL"] = "glm-4.7"
    env["ANTHROPIC_DEFAULT_HAIKU_MODEL"] = "glm-4.7"
d["env"] = env
if deny:
    perms["deny"] = deny
else:
    perms.pop("deny", None)
if perms:
    d["permissions"] = perms
else:
    d.pop("permissions", None)
# write atomically with mode 600 (the file holds tokens), so running sessions never read half a file
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(s), prefix=".settings.", suffix=".tmp")
with os.fdopen(fd, "w") as f:
    json.dump(d, f, indent=2)
os.chmod(tmp, 0o600)
os.replace(tmp, s)
print(mode)
PY
}

backup() { [ -f "$S" ] && install -m 600 "$S" "$S.bak.$(date +%s)"; }

case "${1:-status}" in
  astra)
    [ -f "$ASTRA" ] || { echo "FATAL: $ASTRA missing (the claude-astra launcher settings)"; exit 1; }
    base=$(python3 -c "import json,sys;print((json.load(open(sys.argv[1])).get('env') or {}).get('ANTHROPIC_BASE_URL',''))" "$ASTRA")
    [ -n "$base" ] || { echo "FATAL: no ANTHROPIC_BASE_URL in $ASTRA"; exit 1; }
    code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$base/health/liveliness")
    [ "$code" = 200 ] || { echo "FATAL: $base not healthy (HTTP $code); provider left unchanged"; exit 1; }
    backup
    echo "All Claude Code on this host -> Azure gpt-6.2-astra via $base. Effective next invocation.";;
  zai)
    [ -z "$ZK" ] && { echo "FATAL: ZAI_API_KEY not in $REPO/.env"; exit 1; }
    backup
    echo "All Claude Code -> Z.ai (glm-5.2/glm-4.7). Effective next invocation.";;
  anthropic)
    backup
    echo "All Claude Code -> Anthropic (Max OAuth). Effective next invocation.";;
  status)
    cur=$(python3 - "$S" <<'PY' 2>/dev/null || echo unknown
import json, sys
env = json.load(open(sys.argv[1])).get("env") or {}
base = env.get("ANTHROPIC_BASE_URL", "")
model = env.get("ANTHROPIC_MODEL") or env.get("ANTHROPIC_DEFAULT_OPUS_MODEL", "")
if "z.ai" in base:
    print("zai")
elif "astra" in model:
    print("astra (%s via %s)" % (model, base))
elif base:
    print("custom (%s)" % base)
else:
    print("anthropic")
PY
)
    echo "current claude-code provider: $cur"; exit 0;;
  *) echo "usage: claude-provider.sh [astra|zai|anthropic|status]"; exit 1;;
esac
apply_block "$1"
