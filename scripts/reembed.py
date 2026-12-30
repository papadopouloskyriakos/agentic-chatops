#!/usr/bin/env python3
"""Re-embed the RAG tables with the model in the registry (component rag-embed), without downtime.

  stage    compute new vectors into a sidecar DB; gateway.db is only read. Resumable.
  status   rows staged / missing per table.
  cutover  swap the staged vectors into gateway.db. The old ones are kept in the sidecar (table old_*).
  rollback put the kept vectors back (rows written after the cutover are blanked, backfill fills them).

Vectors of two models must never be mixed: same length, meaningless similarities, no error. So flip
the registry (rag-embed) and run cutover/rollback back to back.
Text per row matches what each table's writer embeds. wiki_articles has no full source text in the
DB: stage it from a copy filled by the real writers (--wiki-from <db>), the rest from its preview.
"""
import argparse
import concurrent.futures as cf
import importlib.util
import json
import os
import sqlite3
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "lib"))
import llm_backend  # noqa: E402
from rag_config import OLLAMA_URL  # noqa: E402

DB = os.environ.get("GATEWAY_DB", "/home/app-user/gateway-state/gateway.db")
SIDE = os.environ.get("REEMBED_SIDECAR", "/home/app-user/gateway-state/reembed-sidecar.db")


def _mod(name, fn):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, fn))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def texts():
    kb, mig = _mod("kb", "kb-semantic-search.py"), _mod("mig", "migrate-embeddings.py")
    return {
        "incident_knowledge": kb.build_embed_text,
        "session_transcripts": lambda r: (r["content"] or "")[:2000],
        "agent_diary": lambda r: f"{r['agent_name']}: {r['entry']}"[:2000],
        "chaos_experiments": mig.build_text_chaos,
        "wiki_articles": lambda r: " | ".join(x for x in (r["title"], r["section"], (r["content_preview"] or "")[:700]) if x),
    }


def side():
    c = sqlite3.connect(SIDE, timeout=60)
    c.execute("PRAGMA journal_mode=WAL")
    c.execute("CREATE TABLE IF NOT EXISTS new_vec (tbl TEXT, id INTEGER, embedding TEXT, PRIMARY KEY (tbl, id)) WITHOUT ROWID")
    c.execute("CREATE TABLE IF NOT EXISTS old_vec (tbl TEXT, id INTEGER, embedding TEXT, PRIMARY KEY (tbl, id)) WITHOUT ROWID")
    return c


def embed(batch):
    req = urllib.request.Request(f"{OLLAMA_URL}/api/embed", headers={"Content-Type": "application/json"},
                                 data=json.dumps({"model": "unused", "input": [t for _, t in batch]}).encode())
    for i in range(8):
        try:
            with llm_backend.urlopen(req, timeout=180, component="rag-embed") as r:
                if not llm_backend.recorded():
                    raise SystemExit("rag-embed is not routed to Azure: refusing to stage GPU vectors")
                return [(rid, json.dumps(v)) for (rid, _), v in zip(batch, json.load(r)["embeddings"])]
        except Exception as e:  # noqa: BLE001
            print(f"  retry {i + 1}: {str(e)[:160]}", flush=True)
            time.sleep(10 * (i + 1))
    raise SystemExit("batch failed 8 times, stopping (stage is resumable)")


def live(conn, tbl):
    return f"SELECT id FROM {tbl} WHERE embedding IS NOT NULL AND embedding <> ''"


def stage(tables, workers, batch_size, wiki_from):
    s, fns = side(), texts()
    g = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=60)
    g.row_factory = sqlite3.Row
    for t in tables:
        done = {r[0] for r in s.execute("SELECT id FROM new_vec WHERE tbl=?", (t,))}
        if t == "wiki_articles" and wiki_from:
            w = sqlite3.connect(f"file:{wiki_from}?mode=ro", uri=True)
            fresh = dict(w.execute("SELECT path, embedding FROM wiki_articles WHERE embedding <> ''"))
            rows = [(t, r["id"], fresh[r["path"]]) for r in g.execute("SELECT id, path FROM wiki_articles") if r["path"] in fresh]
            s.executemany("INSERT OR REPLACE INTO new_vec VALUES (?,?,?)", rows)
            s.commit()
            done |= {r[1] for r in rows}
            print(f"{t}: {len(rows)} taken from {wiki_from}", flush=True)
        todo = [r[0] for r in g.execute(live(g, t)) if r[0] not in done]
        print(f"{t}: {len(done)} staged, {len(todo)} to do", flush=True)

        def batches():
            for i in range(0, len(todo), batch_size):
                ids = todo[i:i + batch_size]
                got = g.execute(f"SELECT * FROM {t} WHERE id IN ({','.join('?' * len(ids))})", ids).fetchall()
                b = [(r["id"], x) for r in got for x in [fns[t](r)] if x and x.strip()]
                if b:
                    yield b
        n, t0, it = 0, time.time(), batches()
        with cf.ThreadPoolExecutor(workers) as ex:
            pending = set()
            while True:
                while len(pending) < workers * 2:
                    b = next(it, None)
                    if b is None:
                        break
                    pending.add(ex.submit(embed, b))
                if not pending:
                    break
                ready, pending = cf.wait(pending, return_when=cf.FIRST_COMPLETED)
                for f in ready:
                    rows = f.result()
                    s.executemany("INSERT OR REPLACE INTO new_vec VALUES (?,?,?)", [(t, *r) for r in rows])
                    s.commit()
                    if (n + len(rows)) // 5000 != n // 5000:
                        print(f"  {t}: {n + len(rows)}/{len(todo)} in {time.time() - t0:.0f}s", flush=True)
                    n += len(rows)
    status(tables)


def status(tables):
    s, g = side(), sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=60)
    miss = 0
    for t in tables:
        ids = {r[0] for r in g.execute(live(g, t))}
        new = {r[0] for r in s.execute("SELECT id FROM new_vec WHERE tbl=?", (t,))}
        miss += len(ids - new)
        print(f"{t}: {len(ids)} embedded rows, {len(ids & new)} staged, {len(ids - new)} missing")
    return miss


def swap(tables, src):
    """Write vectors from sidecar table `src` over gateway.db in short transactions."""
    g = sqlite3.connect(DB, timeout=120)
    g.execute("ATTACH DATABASE ? AS side", (SIDE,))
    for t in tables:
        ids = [r[0] for r in g.execute(live(g, t))]
        if src == "new_vec":
            with g:
                g.execute(f"INSERT OR REPLACE INTO side.old_vec SELECT ?, id, embedding FROM {t} WHERE embedding IS NOT NULL AND embedding <> ''", (t,))
        blank = 0
        for i in range(0, len(ids), 1000):
            part = ids[i:i + 1000]
            vec = dict(g.execute(f"SELECT id, embedding FROM side.{src} WHERE tbl=? AND id IN ({','.join('?' * len(part))})", (t, *part)))
            with g:
                g.executemany(f"UPDATE {t} SET embedding=? WHERE id=?", [(vec.get(x, ""), x) for x in part])
            blank += sum(1 for x in part if x not in vec)
        print(f"{t}: {len(ids)} swapped, {blank} blanked for backfill", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["stage", "status", "cutover", "rollback"])
    ap.add_argument("--table", action="append")
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--batch", type=int, default=32)
    ap.add_argument("--wiki-from")
    ap.add_argument("--max-missing", type=int, default=200)
    a = ap.parse_args()
    tables = a.table or ["incident_knowledge", "agent_diary", "chaos_experiments", "wiki_articles", "session_transcripts"]
    if a.cmd == "stage":
        stage(tables, a.workers, a.batch, a.wiki_from)
    elif a.cmd == "status":
        status(tables)
    elif a.cmd == "cutover":
        if side().execute("SELECT COUNT(*) FROM old_vec").fetchone()[0]:
            raise SystemExit("old_vec is not empty: a cutover already ran; refusing to overwrite the rollback copy")
        if status(tables) > a.max_missing:
            raise SystemExit("too many rows missing: run stage first")
        swap(tables, "new_vec")
    else:
        swap(tables, "old_vec")


if __name__ == "__main__":
    main()
