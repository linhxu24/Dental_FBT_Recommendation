# Frequently-Bought-Together (FBT)

## Role

Purchase-derived cross-sell for a selected product. FBT is independent from
Top Seller, User-CF, Reorder and Multi-behaviour. Behaviour/view signals must
never change FBT score.

## Algorithm

```text
support(A,B) = orders containing A and B
confidence(A->B) = support(A,B) / support(A)
lift(A->B) = confidence(A->B) / probability(B)
ranking = lift * confidence * ln(support + 1)
```

`lab/sql/02_compute_function_dic.sql` and
`production/02_association_engine.sql` apply two-pass downward-closure pruning.

## Important files

- `lab/`: CSV ingestion, evaluation, stakeholder demo and historical report.
- `production/01_feature_tables.sql`: FBT feature tables.
- `production/02_association_engine.sql`: association calculation.
- `production/03_refresh.sql`: atomic refresh.
- `production/04_serving_queries.sql`: FBT serving only; no view boost.
- `production/05_evaluation.sql`: temporal threshold sweep.
- `production/evaluate_mvp_readiness.sql`: rolling and integrity gates.
- `production/run_lab_demo.sql`: production module test on lab data.

## Cart rule

For multiple cart products, query top-N separately per seed and return grouped
results. Never flatten unrelated seed candidates into one global ranking.

## Current validation

Rolling evaluation passes 4/4 windows at `min_support=5` and
`min_confidence=0.15`. Support 15 only passes the latest window, so use support
5 during warm-up and retune as history grows. See
`output/evaluation/fbt_mvp_readiness.md`.

## MVP upgrades

- Define grouped cart-FBT API contract and duplicate-candidate display policy.
- Apply inventory/business filters after candidate generation.
- Benchmark refresh on company volume and add indexes/partitioning if required.
- Add scheduler retries, alerting, freshness SLA and atomic rollback checks.
- Add exposure logs and online attach-rate/basket-size A/B test.
- Obtain domain review for dental relevance and forbidden combinations.
