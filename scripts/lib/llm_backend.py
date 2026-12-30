#!/usr/bin/env python3
"""llm_backend.py — route the former GPU calls (Ollama generate/embed, bge rerank) per component.

Drop-in for urllib.request.urlopen on the Ollama/rerank request a script already builds:

    from llm_backend import urlopen as llm_urlopen
    with llm_urlopen(req, timeout=20, component="rag-synth") as resp: ...

config/model-routing.json decides. Provider `litellm` -> the request is translated, sent to the
shared LiteLLM (Azure EU) and the answer is returned in the SAME Ollama/rerank JSON shape. Any other
provider -> the original request goes out unchanged.

Rules:
  * Only requests to the GPU host are ever re-routed. A script or test pointed at another URL
    (QA mocks, OLLAMA_URL overrides) talks to that URL.
  * generate + rerank FALL BACK to the original GPU request when Azure fails.
  * embed NEVER falls back: nomic and Azure vectors have the same length but are not comparable, so a
    silent fallback would corrupt the index. It raises; callers already treat that as "no vector".
  * ~/gateway.local_models_gpu (touch) forces generate + rerank to the GPU at once. It does not touch
    embed: that is tied to the vectors stored in gateway.db (see scripts/reembed.py).
  * LLM_ROUTE_<COMPONENT>=ollama forces one component to the GPU for one process (evals).

Usage of Azure calls is written to llm_usage here, with the real model and cost; the callers' own
tier-0 bookkeeping must be skipped for those: `if llm_backend.recorded(): return`.

CLI (shell callers): llm_backend.py post <url> --component C [--timeout N] < ollama-payload.json
"""
import io
import json
import os
import re
import sqlite3
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model_routing  # noqa: E402

GPU_HOSTS = {"nl-gpu01"}
SENTINEL = os.path.expanduser("~/gateway.local_models_gpu")
_REPO_ENV = "/app/claude-gateway/.env"
_PREFIX = re.compile(r"^search_(?:query|document): ")
EMBED_DIM = 768
MAX_EMBED_CHARS = 16000  # 8,192-token input limit, dense text runs at ~2-3 chars/token
# USD per token / per search: Azure retail EU Data Zone meters, 2026-12-16.
PRICES = {"gw-azure-gpt-6-luna": (1.2e-7, 6e-7), "gw-azure-embed-3-large": (1.43e-7, 0.0)}
RERANK_USD = 0.0022
_tl = threading.local()

# Azure scores -> the scale of the old local models, so every cut-off in the callers keeps its meaning.
# Percentile-matched 2026-12-16 on the 55 eval/probe queries (embed: x 6,402 rows; rerank: 660 pairs).
# Monotone, so the ranking does not change. Re-measure when either model changes.
_SIM_KNOTS = ((-1, 0), (0, .34), (.05, .397), (.129, .471), (.239, .538), (.366, .599), (.489, .656),
              (.569, .716), (.621, .75), (1, 1))
_RERANK_KNOTS = ((0, 0), (.115, 0), (.172, .0001), (.264, .0005), (.405, .009), (.584, .109), (.694, .442),
                 (.856, .906), (1, 1))


def _interp(x, knots):
    for (x0, y0), (x1, y1) in zip(knots, knots[1:]):
        if x <= x1:
            return y0 + (max(x, x0) - x0) * (y1 - y0) / (x1 - x0)
    return float(knots[-1][1])


def scale_similarity(cos, model):
    """Cosine of two `model` vectors on the nomic-embed-text scale."""
    return _interp(cos, _SIM_KNOTS) if model.startswith("gw-azure-") else cos


def recorded():
    """True when this thread's last llm_backend call was served (and booked) by Azure."""
    return getattr(_tl, "azure", False)


def _key():
    k = os.environ.get("LITELLM_GATEWAY_KEY", "")
    if k:
        return k
    try:
        with open(os.environ.get("GATEWAY_ENV_FILE", _REPO_ENV)) as f:
            for line in f:
                if line.startswith("LITELLM_GATEWAY_KEY="):
                    return line.split("=", 1)[1].strip().strip("\"'")
    except OSError:
        pass
    return ""


def route(component):
    """(api_base, model) when this component is served through LiteLLM, else None."""
    if os.environ.get("LLM_ROUTE_" + component.upper().replace("-", "_"), "") == "ollama":
        return None
    try:
        r = model_routing.resolve(component)
    except Exception:  # unknown component / unreadable registry: leave the request alone
        return None
    if r["provider"] != "litellm" or not str(r["model"]).startswith("gw-azure-"):
        return None
    return os.environ.get("LITELLM_URL", r["api_base"]).rstrip("/"), r["model"]


def embed_model(default="nomic-embed-text"):
    """Name of the model the stored vectors must come from (registry component rag-embed)."""
    if os.environ.get("EMBED_MODEL"):
        return os.environ["EMBED_MODEL"]
    return model_routing.model_for("rag-embed", default)


def _book(model, component, tok_in, tok_out, cost):
    _tl.azure = True
    db = os.environ.get("GATEWAY_DB", "/home/app-user/gateway-state/gateway.db")
    if not os.path.exists(db):
        return
    try:
        conn = sqlite3.connect(db, timeout=5)
        conn.execute("INSERT INTO llm_usage (tier, model, issue_id, input_tokens, output_tokens, cost_usd) "
                     "VALUES (1, ?, ?, ?, ?, ?)",
                     (model.replace("gw-azure-", "azure/"), component, tok_in, tok_out, round(cost, 8)))
        conn.commit()
        conn.close()
    except sqlite3.Error:
        pass


def _call(base, path, body, component, timeout, attempts):
    """POST to LiteLLM; waits out 429/5xx while attempts and time last."""
    deadline = time.time() + timeout
    for i in range(attempts):
        req = urllib.request.Request(base + path, data=json.dumps(body).encode(), headers={
            "Authorization": "Bearer " + _key(), "Content-Type": "application/json",
            "x-litellm-tags": component})
        try:
            with urllib.request.urlopen(req, timeout=max(1, deadline - time.time())) as resp:
                return json.loads(resp.read())
        except urllib.error.HTTPError as e:
            detail = e.read()[:300].decode("utf-8", "replace")
            try:
                wait = float(e.headers.get("retry-after") or 2 ** (i + 1))
            except ValueError:
                wait = 2 ** (i + 1)
            if e.code not in (408, 429, 500, 502, 503, 504) or i == attempts - 1 or time.time() + wait >= deadline:
                raise RuntimeError(f"LiteLLM {e.code}: {detail}") from None
            time.sleep(wait)
    raise RuntimeError("LiteLLM: no attempts left")


def _generate(base, model, p, component, timeout):
    opt = p.get("options") or {}
    prompt, fmt = p.get("prompt", ""), p.get("format")
    body = {"model": model, "messages": [{"role": "user", "content": prompt}]}
    if p.get("system"):
        body["messages"].insert(0, {"role": "system", "content": p["system"]})
    if "temperature" in opt:
        body["temperature"] = opt["temperature"]
    if opt.get("num_predict", 0) > 0:
        body["max_completion_tokens"] = max(16, opt["num_predict"])
    if fmt:
        if "json" not in prompt.lower():  # json_object mode is refused without the word
            body["messages"].append({"role": "user", "content": "Answer in JSON."})
        body["response_format"] = {"type": "json_object"}
    if isinstance(fmt, dict):
        schema = {k: v for k, v in fmt.items() if not k.startswith("$")}
        try:
            d = _call(base, "/v1/chat/completions", dict(body, response_format={
                "type": "json_schema", "json_schema": {"name": "answer", "schema": schema}}), component, timeout, 2)
        except RuntimeError as e:
            if "LiteLLM 400" not in str(e):
                raise
            d = _call(base, "/v1/chat/completions", body, component, timeout, 2)
    else:
        d = _call(base, "/v1/chat/completions", body, component, timeout, 2)
    text = d["choices"][0]["message"].get("content") or ""
    stops = opt.get("stop") or []
    for s in [stops] if isinstance(stops, str) else stops:  # `stop` is refused by this model family
        text = text.split(s, 1)[0]
    u = d.get("usage") or {}
    ti, to = u.get("prompt_tokens", 0), u.get("completion_tokens", 0)
    pi, po = PRICES.get(model, (0, 0))
    _book(model, component, ti, to, ti * pi + to * po)
    if not text.strip():
        raise RuntimeError("empty completion")
    return {"model": model, "response": text, "done": True, "prompt_eval_count": ti, "eval_count": to}


def _embed(base, model, p, component, timeout):
    src = p.get("input", "")
    texts = [_PREFIX.sub("", t)[:MAX_EMBED_CHARS] or " " for t in ([src] if isinstance(src, str) else src)]
    d = _call(base, "/v1/embeddings", {"model": model, "input": texts}, component, timeout, 4)
    vecs = [x["embedding"] for x in sorted(d["data"], key=lambda x: x["index"])]
    if len(vecs) != len(texts) or any(len(v) != EMBED_DIM for v in vecs):
        raise RuntimeError("embedding answer has the wrong shape")
    ti = (d.get("usage") or {}).get("prompt_tokens", 0)
    _book(model, component, ti, 0, ti * PRICES.get(model, (0, 0))[0])
    return {"model": model, "embeddings": [[round(x, 7) for x in v] for v in vecs], "prompt_eval_count": ti}


def _rerank(base, model, p, component, timeout):
    docs = [x or " " for x in p["documents"]]
    d = _call(base, "/rerank", {"model": model, "query": p["query"], "documents": docs,
                                "top_n": p.get("top_k", len(docs))}, component, timeout, 2)
    units = ((d.get("meta") or {}).get("billed_units") or {}).get("search_units", 1) or 1
    _book(model, component, 0, 0, units * RERANK_USD)
    return {"model": model, "ranked": [{"index": r["index"], "score": round(_interp(r["relevance_score"], _RERANK_KNOTS), 6)} for r in d["results"]]}


_HANDLERS = {"/api/generate": _generate, "/api/embed": _embed, "/rerank": _rerank}


def urlopen(req, timeout=60, component="rag-synth"):
    _tl.azure = False
    u = urllib.parse.urlparse(req.full_url)
    handler = _HANDLERS.get(u.path)
    is_embed = u.path == "/api/embed"
    target = route(component) if handler and (u.hostname or "").split(".")[0] in GPU_HOSTS else None
    if target and not is_embed and os.path.exists(SENTINEL):
        target = None
    if target is None:
        return urllib.request.urlopen(req, timeout=timeout)
    try:
        out = handler(target[0], target[1], json.loads(req.data), component, timeout if is_embed else min(timeout, 60))
        return io.BytesIO(json.dumps(out).encode())
    except Exception as e:  # noqa: BLE001 — any Azure problem: GPU for generate/rerank, error for embed
        _tl.azure = False
        if is_embed:
            raise urllib.error.URLError(f"azure embed failed: {e}") from e
        print(f"[llm-backend] {component}: azure failed ({str(e)[:200]}), using the GPU", file=sys.stderr)
        return urllib.request.urlopen(req, timeout=timeout)


def _main(argv):
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["post"])
    ap.add_argument("url")
    ap.add_argument("--component", required=True)
    ap.add_argument("--timeout", type=float, default=180)
    a = ap.parse_args(argv)
    req = urllib.request.Request(a.url, data=sys.stdin.buffer.read(), headers={"Content-Type": "application/json"})
    try:
        with urlopen(req, timeout=a.timeout, component=a.component) as r:
            sys.stdout.write(r.read().decode())
    except Exception as e:  # noqa: BLE001 — same contract as `curl -s`: empty stdout, non-zero exit
        print(f"[llm-backend] {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
