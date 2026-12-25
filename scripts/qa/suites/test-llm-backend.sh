#!/usr/bin/env bash
# scripts/lib/llm_backend.py: former GPU calls routed to Azure through LiteLLM. Offline (local mock).
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
source "$REPO_ROOT/scripts/qa/lib/assert.sh"
export QA_SUITE_NAME="llm-backend"

OUT=$(cd "$REPO_ROOT/scripts/lib" && env -u EMBED_MODEL LITELLM_GATEWAY_KEY=test-key GATEWAY_DB=/nonexistent python3 - 2>&1 <<'PY'
import http.server, io, json, os, threading, urllib.request
import llm_backend as b
seen, mode = [], {"code": 200}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"]))); seen.append((self.path, body))
        if mode["code"] != 200:
            self.send_response(mode["code"]); self.end_headers(); return
        if "embeddings" in self.path:
            a = {"data": [{"index": i, "embedding": [0.1] * 768} for i in range(len(body["input"]))][::-1], "usage": {"prompt_tokens": 3}}
        elif "rerank" in self.path:
            a = {"results": [{"index": 1, "relevance_score": 0.9}, {"index": 0, "relevance_score": 0.1}]}
        else:
            a = {"choices": [{"message": {"content": "one\ntwo"}}], "usage": {"prompt_tokens": 5, "completion_tokens": 2}}
        d = json.dumps(a).encode(); self.send_response(200); self.end_headers(); self.wfile.write(d)
srv = http.server.HTTPServer(("127.0.0.1", 0), H); threading.Thread(target=srv.serve_forever, daemon=True).start()
os.environ["LITELLM_URL"] = f"http://127.0.0.1:{srv.server_port}"
b.SENTINEL = "/nonexistent/sentinel"
gpu = []
real = urllib.request.urlopen
def fake(req, timeout=None):
    if "nl-gpu01" in req.full_url:
        gpu.append(req.full_url); return io.BytesIO(b'{"response":"gpu"}')
    return real(req, timeout=timeout)
urllib.request.urlopen = fake
def call(path, body, comp, host="nl-gpu01:11441"):
    return json.load(b.urlopen(urllib.request.Request(f"http://{host}{path}", data=json.dumps(body).encode()), timeout=5, component=comp))
def ok(name, cond): print(("OK " if cond else "BAD ") + name)
gen = {"model": "qwen2.5:7b", "prompt": "hi", "options": {"temperature": 0, "num_predict": 40, "stop": ["\n"]}}
d = call("/api/generate", gen, "rag-rewrite"); sent = seen[-1][1]
ok("generate_translated", d["response"] == "one" and sent["max_completion_tokens"] == 40 and "stop" not in sent and "max_tokens" not in sent)
ok("generate_recorded_flag", b.recorded())
call("/api/generate", dict(gen, format="json"), "rag-rewrite")
ok("json_mode_mentions_json", seen[-1][1]["response_format"] == {"type": "json_object"} and "JSON" in json.dumps(seen[-1][1]["messages"]))
call("/api/generate", dict(gen, format={"$schema": "x", "type": "object"}), "teacher-agent")
ok("schema_mode", seen[-1][1]["response_format"]["json_schema"]["schema"] == {"type": "object"})
d = call("/api/embed", {"model": "x", "input": ["search_document: a", "b"]}, "rag-embed")
ok("embed_prefix_stripped", seen[-1][1]["input"] == ["a", "b"] and len(d["embeddings"]) == 2)
d = call("/rerank", {"query": "q", "documents": ["a", "b"], "top_k": 2}, "rag-rerank")
ok("rerank_shape_and_scale", d["ranked"][0]["index"] == 1 and d["ranked"][0]["score"] > 0.9 and d["ranked"][1]["score"] == 0)
mode["code"] = 400
d = call("/api/generate", gen, "rag-rewrite")
ok("generate_falls_back_to_gpu", d["response"] == "gpu" and not b.recorded())
n = len(gpu)
try: call("/api/embed", {"input": "a"}, "rag-embed"); ok("embed_never_falls_back", False)
except OSError: ok("embed_never_falls_back", len(gpu) == n)
mode["code"] = 200; b.SENTINEL = "/"; n = len(seen)
call("/api/generate", gen, "rag-rewrite"); ok("sentinel_forces_gpu", len(seen) == n)
call("/api/embed", {"input": "a"}, "rag-embed"); ok("sentinel_leaves_embed_on_azure", len(seen) == n + 1)
b.SENTINEL = "/nonexistent/sentinel"; n = len(seen)
call("/api/generate", gen, "rag-rewrite", host=f"127.0.0.1:{srv.server_port}")
ok("other_hosts_untouched", seen[n][0] == "/api/generate")
xs = [i / 100 for i in range(101)]
ok("scales_monotone", all(b._interp(x, k) <= b._interp(y, k) for k in (b._SIM_KNOTS, b._RERANK_KNOTS) for x, y in zip(xs, xs[1:])))
ok("nomic_scale_unchanged", b.scale_similarity(0.42, "nomic-embed-text") == 0.42)
PY
)
for t in generate_translated generate_recorded_flag json_mode_mentions_json schema_mode embed_prefix_stripped \
         rerank_shape_and_scale generate_falls_back_to_gpu embed_never_falls_back sentinel_forces_gpu \
         sentinel_leaves_embed_on_azure other_hosts_untouched scales_monotone nomic_scale_unchanged; do
  start_test "$t"
  assert_contains "$OUT" "OK $t"
  end_test
done

start_test "no_direct_gpu_call_left"
  left=$(cd "$REPO_ROOT/scripts" && grep -lE '/api/(embed|generate)"|/rerank"' *.py lib/*.py | xargs grep -L 'llm_backend' || true)
  assert_eq "" "$left"
end_test
