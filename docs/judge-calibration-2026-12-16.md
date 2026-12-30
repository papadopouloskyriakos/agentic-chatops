# Judge Calibration Baseline — 2026-12-16

> `claude-cc-haiku` was **Haiku 5.5** (`claude-haiku-5-5`, 60 of 60 in the claude-proxy log). The April baseline used Haiku 4.5 and judged gemma3:12b on other search results, so the two reports are not directly comparable.

Dual-scored 60 queries (50 hard-retrieval-v2 + 10 hard-kg) with both **Haiku claude-cc-haiku** (reference) and the gateway judge **gw-azure-gpt-6-luna (60)** (called local below). Retrieval ran once per query so both judges saw identical top-5 docs.

## Overall

| Metric | Value |
|---|---|
| Cases | 60 |
| Complete (both judged) | 60 |
| **Agreement rate** | **88.3%** |
| False positives (local hit, Haiku miss) | 0 |
| False negatives (local miss, Haiku hit) | 7 |
| Haiku hit rate | 54/60 (90.0%) |
| Local hit rate | 47/60 (78.3%) |
| Δ | -11.7 pp |

## By category

| Category | Agreement |
|---|---|
| abbreviation | 1/1 (100.0%) |
| architecture | 3/4 (75.0%) |
| causal-ambiguity | 1/1 (100.0%) |
| config | 1/1 (100.0%) |
| corroboration | 2/2 (100.0%) |
| cost | 1/1 (100.0%) |
| cross-signal | 1/1 (100.0%) |
| diagnostic | 1/1 (100.0%) |
| hostname-chain | 1/1 (100.0%) |
| hostname-specific | 1/1 (100.0%) |
| kg | 7/10 (70.0%) |
| meta | 4/4 (100.0%) |
| metric-recall | 1/1 (100.0%) |
| monitoring | 1/1 (100.0%) |
| multi-hop | 4/4 (100.0%) |
| negation | 1/1 (100.0%) |
| oblique | 2/3 (66.7%) |
| oblique-phrase | 1/1 (100.0%) |
| obscure | 1/1 (100.0%) |
| operational | 1/1 (100.0%) |
| ops | 1/1 (100.0%) |
| ops-policy | 1/1 (100.0%) |
| policy | 3/3 (100.0%) |
| recency | 1/2 (50.0%) |
| silent-failure | 1/1 (100.0%) |
| similar-hostnames | 1/1 (100.0%) |
| specific-cmd | 1/2 (50.0%) |
| specific-incident | 3/3 (100.0%) |
| specific-value | 1/1 (100.0%) |
| subtle-distinction | 1/1 (100.0%) |
| symptom-to-root | 1/1 (100.0%) |
| synthesis | 1/1 (100.0%) |
| timeboxed | 1/1 (100.0%) |

## Disagreements

### False positives (local says hit, Haiku says miss)


### False negatives (local says miss, Haiku says hit)

- `H15` (recency)
- `H28` (oblique)
- `H41` (specific-cmd)
- `H46` (architecture)
- `KG02` (kg)
- `KG03` (kg)
- `KG06` (kg)

## How to interpret

- **Agreement rate** is the headline number. ≥95% means the local judge is a safe drop-in; 85-95% means absolute hit-rate numbers are comparable but noisy across week-over-week comparisons; <85% means the two are materially different judges and the local-era and Haiku-era trend lines should not be charted together.
- **FP rate** indicates whether local is looser than Haiku (calls borderline cases 'hit' that Haiku would reject). FP-heavy drift makes hit-rate numbers look artificially high.
- **FN rate** indicates whether local is stricter than Haiku (misses hits Haiku would accept). FN-heavy drift makes the pipeline look worse than it is.

Repeat this calibration annually or after any change to the judge model/prompt/rubric. Results persisted at `judge-calibration-2026-12-16.json`.
