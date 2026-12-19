#!/usr/bin/env python3
"""G6: Sync SQLite embeddings to a local FAISS HNSW index. Parallel-write path.

Read path stays on SQLite until migration trigger (see bench-vector-search.py).
This script keeps a ready-to-cut-over index up to date as a cron job.

Output: `/var/claude-gateway/vector-indexes/{table}.faiss` + `{table}.idmap.json`

Usage:
  faiss-index-sync.py            # sync all tables
  faiss-index-sync.py --table incident_knowledge
  faiss-index-sync.py --verify   # sanity check existing indexes
"""
import argparse
import json
import os
import sqlite3
import sys
import time

import numpy as np
import faiss

_script_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(_script_dir, "lib"))
from rag_config import EMBED_TABLES  # noqa: E402
import llm_backend  # noqa: E402

DB_PATH = os.environ.get(
    "GATEWAY_DB",
    os.path.expanduser("~/gitlab/products/cubeos/claude-context/gateway.db"),
)
INDEX_DIR = os.environ.get(
    "FAISS_INDEX_DIR",
    "/var/claude-gateway/vector-indexes",
)
DIM = 768
EMBED_MODEL_VERSION = llm_backend.embed_model()

# (pk_col, label_col) per table. Keep in sync with rag_config.EMBED_TABLES —
# the assert below catches accidental drift between what the retriever signals
# over and what FAISS pre-indexes.
TABLES = {
    "incident_knowledge": ("id", "issue_id"),
    "wiki_articles": ("id", "path"),
    "session_transcripts": ("id", "issue_id"),
    "chaos_experiments": ("id", "experiment_id"),
}
_missing = set(EMBED_TABLES) - set(TABLES.keys())
assert not _missing, f"FAISS sync TABLES missing rag_config.EMBED_TABLES entries: {_missing}"


def build_index_for_table(table, pk_col, label_col, verbose=True):
    # Stream rows into one preallocated float32 array. The old fetchall() held every
    # embedding as a ~10 KB JSON string AND as a Python float list at the same time:
    # 2-3.4 GB peak at 88k vectors, over Cronicle's global job_memory_max (1 GB), so
    # every run from 2026-11-04 01:45 was aborted mid-build (IFRNLLEI01PRD-2992).
    # Peak is now about 2x N x DIM x 4 bytes (this array + the index's own copy).
    where = "WHERE embedding IS NOT NULL AND embedding != ''"
    conn = sqlite3.connect(DB_PATH)
    try:
        n = conn.execute(f"SELECT COUNT(*) FROM {table} {where}").fetchone()[0]
        if not n:
            if verbose:
                print(f"[{table}] no embeddings to index")
            return 0
        arr = np.empty((n, DIM), dtype=np.float32)
        idmap = []
        i = 0
        cur = conn.execute(f"SELECT {pk_col}, {label_col}, embedding FROM {table} {where}")
        for pk, label, emb in cur:
            if i >= n:  # rows added after the COUNT are picked up by the next run
                break
            try:
                v = json.loads(emb)
            except Exception:
                continue
            if len(v) != DIM:
                continue
            arr[i] = v
            idmap.append({"pk": pk, "label": label})
            i += 1
    finally:
        conn.close()
    arr = arr[:i]
    # Normalize for cosine-via-inner-product (in place, no second N x DIM copy)
    norms = np.linalg.norm(arr, axis=1, keepdims=True)
    norms[norms == 0] = 1.0
    arr /= norms

    # HNSW index — best speed/recall balance at our scale
    index = faiss.IndexHNSWFlat(DIM, 32, faiss.METRIC_INNER_PRODUCT)
    index.hnsw.efConstruction = 128
    index.hnsw.efSearch = 64
    index.add(arr)
    del arr  # the index holds its own copy

    os.makedirs(INDEX_DIR, exist_ok=True)
    index_path = os.path.join(INDEX_DIR, f"{table}.faiss")
    idmap_path = os.path.join(INDEX_DIR, f"{table}.idmap.json")

    # Atomic replace: the retriever (kb-semantic-search.py) reads these files directly,
    # so never let it see a half-written index or idmap.
    tmp_index = f"{index_path}.tmp.{os.getpid()}"
    tmp_idmap = f"{idmap_path}.tmp.{os.getpid()}"
    faiss.write_index(index, tmp_index)
    with open(tmp_idmap, "w") as f:
        json.dump({
            "table": table,
            "count": len(idmap),
            "dim": DIM,
            "embed_model": EMBED_MODEL_VERSION,
            "index_type": "HNSW_Flat",
            "synced_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "idmap": idmap,
        }, f)
    os.replace(tmp_index, index_path)
    os.replace(tmp_idmap, idmap_path)

    if verbose:
        print(f"[{table}] indexed {len(idmap)} vectors -> {index_path}")
    return len(idmap)


def verify(table, pk_col, label_col):
    index_path = os.path.join(INDEX_DIR, f"{table}.faiss")
    idmap_path = os.path.join(INDEX_DIR, f"{table}.idmap.json")
    if not os.path.exists(index_path):
        print(f"[{table}] MISSING index at {index_path}")
        return False
    with open(idmap_path) as f:
        meta = json.load(f)
    index = faiss.read_index(index_path)
    print(f"[{table}] count={meta['count']}, dim={meta['dim']}, synced_at={meta['synced_at']}, n_in_index={index.ntotal}")
    if meta["embed_model"] != EMBED_MODEL_VERSION:
        print(f"  WARNING: embed model drift {meta['embed_model']} -> {EMBED_MODEL_VERSION}; rebuild recommended")
        return False
    return meta["count"] == index.ntotal


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--table", help="specific table; default all")
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()

    tables = [args.table] if args.table else list(TABLES.keys())
    if args.verify:
        ok = all(verify(t, *TABLES[t]) for t in tables)
        sys.exit(0 if ok else 1)

    total = 0
    t0 = time.time()
    for t in tables:
        total += build_index_for_table(t, *TABLES[t])
    dt = time.time() - t0
    print(f"synced {total} vectors across {len(tables)} tables in {dt:.1f}s")


if __name__ == "__main__":
    main()
