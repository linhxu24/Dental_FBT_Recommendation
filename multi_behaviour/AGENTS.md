# Weighted Multi-behaviour Recommendation

## Role

Session-intent recommendation from search/click/view/wishlist/cart/checkout
events. This module is separate from FBT and does not modify FBT association
or score.

## Current technique

Weighted event intent with recency decay plus weighted item co-visitation:

```text
session_intent = event_weight * 0.5^(age / half_life)
candidate_score = session_intent_vector * item_similarity
```

Current default weights are explicit in `src/multi_behaviour/model.py` and are
only POC starting values.

## Files

- `src/multi_behaviour/model.py`: validation, co-visitation and serving.
- `data/sample_events.csv`: synthetic contract example, not company evidence.
- `tests/test_model.py`: weighted candidate and seen-item exclusion tests.
- `tools/generate_synthetic_events.py`: model-independent synthetic generator.
- `tools/evaluate_temporal.py`: validation tuning and locked final test.
- `tools/benchmark_serving.py`: local latency evidence.
- `tools/build_mvp_artifact.py`: quality-gated similarity artifact.
- `tools/prepare_company_events.py`: maps the company analytics export and
  derives 30-minute customer sessions without treating order-level rows as
  product purchase ground truth.
- `sql/publish_mvp.sql`: atomic similarity publisher.
- `../data/multi-behaviour-data/`: reproducible event dataset.

## Run

```bash
PYTHONPATH=multi_behaviour/src python3 -m pytest multi_behaviour/tests -q
PYTHONPATH=multi_behaviour/src python3 -m multi_behaviour --session-id demo
```

Company event replay:

```bash
PYTHONPATH=multi_behaviour/src python3 \
  multi_behaviour/tools/prepare_company_events.py \
  --input data/data-view-addtocard-purchase.csv \
  --output output/evaluation/company_event_replay/normalized_events.csv \
  --summary output/evaluation/company_event_replay/data_profile.json

PYTHONPATH=multi_behaviour/src python3 \
  multi_behaviour/tools/evaluate_temporal.py \
  --events output/evaluation/company_event_replay/normalized_events.csv \
  --output output/evaluation/company_event_replay/multi_behaviour \
  --target-event-type add_to_cart --novel-target-only \
  --evidence-scope company_analytics_next_add_to_cart
```

## Current status

Synthetic offline quality gate passes against Top Seller and flat co-visitation;
the versioned publisher and SQL session-serving contract are implemented. P95
local serving is below 3 ms. Final company acceptance still requires real event
mapping and online A/B evidence. See
`output/evaluation/multi_behaviour_mvp_readiness.md`.

## MVP upgrades

- Approve event taxonomy, weights, session timeout, retention and privacy.
- Collect real event/exposure data with stable event IDs and timestamps.
- Build strict temporal next-item evaluation and popularity/co-visitation baselines.
- Tune weights/half-life; do not hardcode POC defaults in production.
- Add low-latency session store/cache and stale-session cleanup.
- Add inventory/cart-removal/business filtering and online CTR/add-to-cart A/B test.
