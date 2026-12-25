"""Tracked files that scheduled jobs rewrite in place in the live checkout.

Only list a file here when a job can rebuild it completely: sync-live-checkout.py throws away the
live copy when main has a newer one. Used by sync-live-checkout.py and check-repo-deploy-drift.py;
keep REGEN_PATHS in commit-regen-artifacts.sh in step.
"""
GENERATED = (
    "wiki/",
    "config/component-registry.json",
    "config/curriculum.json",
    "config/interaction-graph.json",
    "config/orchestration-scorecard.json",
    "docs/crontab-reference.md",
    "docs/host-blast-radius.md",
    "docs/network-addresses.md",
    "docs/rag-architecture-current.md",
    "docs/rag-metrics-reference.md",
    "scripts/eval-sets/discovery.json",
)


def is_generated(path):
    return any(path.startswith(g) if g.endswith("/") else path == g for g in GENERATED)
