#!/usr/bin/env bash
# litellm-gateway-setup.sh — idempotently provision the gateway's models + virtual key on the
# EXISTING shared LiteLLM (nllitellm01, v1.85.0). The gateway does NOT run its own LiteLLM:
# gateway models (gw-*) + a gateway-scoped virtual key are added via the admin API into LiteLLM's
# postgres DB, so omoikane's config.yaml model_list is NEVER touched. Re-runnable (skips existing).
#
# The LiteLLM master key is fetched transiently over SSH (NEVER stored gateway-side); only the
# scoped virtual key lands in .env (LITELLM_GATEWAY_KEY, gitignored). Per-key/per-model spend is
# tracked in LiteLLM's postgres + exported to its Prometheus. This is Plane B of the model-
# orchestration design (Plane A = the dispatched-session Anthropic<->Z.ai switch, claude-provider.sh).
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LL="${LITELLM_URL:-http://10.0.181.X:4000}"
LL_HOST="${LITELLM_HOST:-10.0.181.X}"
ENV_FILE="${GATEWAY_ENV_FILE:-$REPO/.env}"

MK=$(ssh -i ~/.ssh/one_key -o ConnectTimeout=8 -o StrictHostKeyChecking=no root@"$LL_HOST" \
  'docker exec litellm-litellm-1 env 2>/dev/null | grep "^LITELLM_MASTER_KEY=" | cut -d= -f2-' 2>/dev/null)
[ -z "$MK" ] && { echo "FATAL: could not fetch LiteLLM master key from $LL_HOST"; exit 1; }
ZK=$(grep '^ZAI_API_KEY=' "$ENV_FILE" | head -1 | cut -d= -f2-)
DK=$(grep '^DEEPSEEK_API_KEY=' "$ENV_FILE" | head -1 | cut -d= -f2-)
MSK=$(grep '^MISTRAL_API_KEY=' "$ENV_FILE" | head -1 | cut -d= -f2-)

have=$(curl -s "$LL/v1/models" -H "Authorization: Bearer $MK" 2>/dev/null \
  | python3 -c "import json,sys;print(' '.join(m['id'] for m in json.load(sys.stdin).get('data',[])))" 2>/dev/null)

add(){ # name litellm_model api_base auth_key
  local n="$1" m="$2" base="$3" key="$4"
  echo " $have " | grep -qw "$n" && { echo "  = $n (exists)"; return; }
  local p="{\"model\":\"$m\",\"api_key\":\"$key\""; [ -n "$base" ] && p="$p,\"api_base\":\"$base\""; p="$p}"
  local r; r=$(curl -s "$LL/model/new" -H "Authorization: Bearer $MK" -H "Content-Type: application/json" \
    -d "{\"model_name\":\"$n\",\"litellm_params\":$p}")
  echo "  + $n: $(echo "$r" | python3 -c "import json,sys;d=json.load(sys.stdin);print(d.get('model_name',str(d.get('error',d))[:80]))" 2>/dev/null)"; }

# Gateway model catalog — provider-routed through the shared LiteLLM (Anthropic + Z.ai/GLM):
add gw-mistral-large "mistral/mistral-large-latest"        ""                               "$MSK"
add gw-deepseek      "deepseek/deepseek-v4-pro"            ""                               "$DK"
add gw-glm-opus      "anthropic/glm-5.2"                   "https://api.z.ai/api/anthropic" "$ZK"
add gw-glm-sonnet    "anthropic/glm-4.7"                   "https://api.z.ai/api/anthropic" "$ZK"

# Azure (EU Data Zone, swedencentral, account claude-gateway-nl): the gateway's former GPU models.
# The Azure key is read transiently with the az CLI and only stored in LiteLLM's DB. Payloads go
# through stdin so no key shows up in a process list. Prices = Azure retail DZ meters, 2026-12-16.
AZ_ACCT="${AZURE_GATEWAY_ACCOUNT:-claude-gateway-nl}"; AZ_RG="${AZURE_GATEWAY_RG:-rg-omoikane-weu}"
AZK=$(az cognitiveservices account keys list -g "$AZ_RG" -n "$AZ_ACCT" --query key1 -o tsv 2>/dev/null)
add_json(){ # name litellm_params_json(without api_key) model_info_json
  echo " $have " | grep -qw -- "$1" && { echo "  = $1 (exists)"; return; }
  AZK="$AZK" N="$1" P="$2" I="${3:-{\}}" python3 -c "
import json,os
p=json.loads(os.environ['P']); p['api_key']=os.environ['AZK']
print(json.dumps({'model_name':os.environ['N'],'litellm_params':p,'model_info':json.loads(os.environ['I'])}))" \
  | curl -s "$LL/model/new" -H "Authorization: Bearer $MK" -H "Content-Type: application/json" -d @- \
  | python3 -c "import json,sys;d=json.load(sys.stdin);print('  +',d.get('model_name') or 'FAILED: '+str(d.get('error',d))[:120])"; }
AZ_MODELS="gw-azure-gpt-6-luna gw-azure-embed-3-large gw-azure-rerank-v4-fast"
if [ -n "$AZK" ]; then
  B="https://$AZ_ACCT.cognitiveservices.azure.com"
  add_json gw-azure-gpt-6-luna "{\"model\":\"azure/gpt-6-luna\",\"api_base\":\"$B\",\"api_version\":\"2025-01-01-preview\",\"extra_body\":{\"reasoning_effort\":\"none\"},\"drop_params\":false,\"input_cost_per_token\":1.2e-7,\"output_cost_per_token\":6e-7}" '{"mode":"chat"}'
  add_json gw-azure-embed-3-large "{\"model\":\"azure/text-embedding-3-large\",\"api_base\":\"$B\",\"api_version\":\"2025-01-01-preview\",\"dimensions\":768,\"input_cost_per_token\":1.43e-7,\"output_cost_per_token\":0}" '{"mode":"embedding"}'
  add_json gw-azure-rerank-v4-fast "{\"model\":\"cohere/Cohere-rerank-v4.0-fast\",\"api_base\":\"https://$AZ_ACCT.services.ai.azure.com/providers/cohere\",\"input_cost_per_query\":0.0022}" '{"mode":"rerank"}'
else echo "  ! no Azure key (az login?): gw-azure-* not checked"; fi

# Gateway-scoped virtual key (per-key spend) — only if not already provisioned:
if ! grep -q '^LITELLM_GATEWAY_KEY=' "$ENV_FILE"; then
  resp=$(curl -s "$LL/key/generate" -H "Authorization: Bearer $MK" -H "Content-Type: application/json" \
    -d '{"models":["gw-mistral-large","gw-deepseek","gw-glm-opus","gw-glm-sonnet"],"key_alias":"gateway-api-plane","metadata":{"project":"claude-gateway"}}')
  VK=$(echo "$resp" | python3 -c "import json,sys;print(json.load(sys.stdin).get('key',''))" 2>/dev/null)
  if [ -n "$VK" ]; then
    printf '\n# LiteLLM gateway-api-plane virtual key (scoped to gw-*, DB-stored on nllitellm01)\nLITELLM_GATEWAY_KEY=%s\n' "$VK" >> "$ENV_FILE"
    echo "  + virtual key 'gateway-api-plane' -> .env"
  else echo "  ! key gen failed: ${resp:0:100}"; fi
else echo "  = gateway-api-plane key (already in .env)"; fi

# Let the existing gateway key use the gw-azure-* models and the calibration reference too (union, never
# drops a model). claude-cc-haiku = claude-proxy on the same host (subscription seats, no per-token bill).
EXTRA_MODELS="claude-cc-haiku"; [ -n "$AZK" ] && EXTRA_MODELS="$AZ_MODELS $EXTRA_MODELS"
GK=$(grep -m1 '^LITELLM_GATEWAY_KEY=' "$ENV_FILE" | cut -d= -f2-)
if [ -n "$GK" ]; then
  LL="$LL" MK="$MK" GK="$GK" EXTRA_MODELS="$EXTRA_MODELS" python3 - <<'PY'
import json, os, urllib.parse, urllib.request
E = os.environ
def call(path, body=None):
    r = urllib.request.Request(E["LL"] + path, data=json.dumps(body).encode() if body else None,
        headers={"Authorization": "Bearer " + E["MK"], "Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(r, timeout=30))
info = lambda: call("/key/info?key=" + urllib.parse.quote(E["GK"]))["info"]["models"]
cur = info(); want = cur + [m for m in E["EXTRA_MODELS"].split() if m not in cur]
if cur and want != cur:          # an empty list means "all models": leave it alone
    call("/key/update", {"key": E["GK"], "models": want})
print("  = gateway key models:", ", ".join(info()) or "(all)")
PY
fi
echo "done. (per-component spend: pass metadata {\"tags\":[\"<component>\"]} on requests, or mint a per-component key.)"
