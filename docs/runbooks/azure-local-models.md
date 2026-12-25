# Runbook: former GPU models on Azure

Since 2026-12-16 the calls that went to Ollama and the reranker on nl-gpu01 go to Azure (EU Data
Zone, account `claude-gateway-nl`) through LiteLLM on nllitellm01. Code: `scripts/lib/llm_backend.py`.
Which component uses which model: `config/model-routing.json`. Record and open points: IFRNLLEI01PRD-3062.

| Was | Now | If Azure fails |
|---|---|---|
| qwen2.5:7b, gemma3:12b | `gw-azure-gpt-6-luna` | same request goes to the GPU |
| bge-reranker-v2-m3 | `gw-azure-rerank-v4-fast` | same request goes to the GPU |
| nomic-embed-text | `gw-azure-embed-3-large` (768 dims) | no vector: search uses keywords only |

## Switch back to the GPU

- **Generate + rerank, at once:** `touch ~/gateway.local_models_gpu` (`rm` to return).
- **One component, one process:** `LLM_ROUTE_RAG_RERANK=ollama <command>`.
- **Embeddings:** the stored vectors must change with the model. Set `rag-embed` in
  `config/model-routing.json` to provider `ollama`, model `nomic-embed-text`, then at once:
  REDACTED scripts/reembed.py rollback && python3 scripts/faiss-index-sync.py`.
  The old vectors are in `~/gateway-state/reembed-sidecar.db`. Rows written after the cutover come back
  blank and must be re-embedded. Deleting the sidecar ends this option.

Mixing vectors of two models gives no error (same length), only meaningless results.

## If the Azure credit runs out

A kill switch outside this repo stops the whole Azure subscription when the credit is nearly used up. It deletes
the model deployments of every AI account, `claude-gateway-nl` included, and renews their keys. The forecast date
is in IFRNLLEI01PRD-3062.

- **Signs:** every `gw-azure-*` call fails, the breaker `rag_embed_ollama` is open, search finds keywords only.
- **Then:** generate + rerank go to the GPU by themselves. For embeddings, do the rollback under "Switch back to the GPU".
- **Going back to Azure:** recreate the three deployments, delete the three `gw-azure-*` models in LiteLLM, then run
  `scripts/litellm-gateway-setup.sh`. It skips models that still exist, so without the delete they keep the old key.
  After an embedding rollback, also follow "Change the embedding model". Not tested yet.

## Change the embedding model

1. REDACTED scripts/reembed.py stage` with the new route (reads gateway.db only, resumable).
2. `scripts/backup-gateway-db.sh` with `FORCE=1`.
3. Deploy the route, then at once `reembed.py stage` (catch-up), `cutover`, `faiss-index-sync.py`.
4. Re-measure the score mapping in `llm_backend.py` (`_SIM_KNOTS`) and run `scripts/run-hard-eval.py`.

## Scores

Azure similarity and rerank scores sit on another scale. `llm_backend.py` maps both onto the old scale,
so the cut-offs in `kb-semantic-search.py` keep their meaning. The mapping is monotone: ranking is unchanged.

## Limits

- The reranker allows 100 requests/minute; the regional quota is shared with other groups. A search uses
  one call (`RERANK_VARIANTS`). Beyond the limit, calls fall back to the GPU.
- `gpt-6-luna` refuses `max_tokens` and `stop`; the module translates both.
- Usage and cost: `llm_usage`, models `azure/*`, `issue_id` = the component.

## What still uses the GPU

- claude-gateway: only the fallback for generate + rerank.
- Other projects call it directly (finops-agora, healthops and others), so it cannot be switched off.
- `claude-proxy` on nllitellm01 (Claude subscription seats behind LiteLLM) is not part of this route.
  The gateway uses it for one thing: the Haiku reference in `judge-calibration.py`.

## Judge calibration

`scripts/judge-calibration.py` (manual, about 6 minutes) compares the live `llm-judge` route with Haiku through
`claude-proxy` (`claude-cc-haiku`, subscription, no per-token bill). The report names the gateway model that
answered. The Haiku name is an alias: read the version in `docker logs claude-proxy` on nllitellm01.

Baseline for `gpt-6-luna`: `docs/judge-calibration-2026-12-16.md`, 60 cases, reference Haiku 5.5. Agreement
88.3 %; 7 disagreements, all cases that Haiku accepts and `gpt-6-luna` rejects; hit rate 78.3 % against 90.0 %.
So this judge is the stricter one: its hit rates read low, and they can't be compared with the gemma3:12b era.

## Hard eval (50 questions)

| | 2026-12-14, GPU | 2026-12-16, Azure |
|---|---|---|
| judge hit@5 (judge model differs: gemma / gpt-6-luna) | 0.70 | 0.82 |
| keyword hit@5 | 0.42 | 0.48 |
| precision@5 | 0.208 | 0.180 |
| median / p95 latency (8 / 2 parallel) | 18.2 s / 50.0 s | 5.4 s / 10.1 s |
