# Reorder Recommendation

## Role

Recommend previously purchased products near an estimated repurchase date.
Reorder is separate from User-CF, which excludes already purchased products.

## Current technique

Explainable rule-based cycle estimation per `(customer_id, product_id)`:

```text
expected_next = last_purchase + median_purchase_interval
score = repeat_confidence * interval_stability * urgency
```

Requires at least two distinct purchase dates for candidates and three for
timing evaluation.

## Files

- `src/reorder/model.py`: normalization, candidates and timing evaluation.
- `src/reorder/cli.py`: POC runner over transaction CSV.
- `scripts/build_mvp_artifact.py`: guarded versioned artifact builder.
- `sql/publish_mvp.sql`: atomic publisher into shared customer recommendations.
- `tests/test_model.py`: regular-cycle candidate/evaluation tests.

## Current result

On `data_2026.csv`: 387 top-5 candidate rows for 140 customers. Timing
evaluation covers 397 customer-product histories; MAE is about 10.89 days and
74.1% fall within 14 days. The technical publish/serving path is implemented,
but remains blocked unless business explicitly approves the reminder policy.

## MVP upgrades

- Business must approve reminder horizon and cost of early/late reminders.
- Use a longer window; short data can make median intervals unstable.
- Handle returns, subscriptions, stock-outs and irregular bulk purchases.
- Define per-category cadence constraints and minimum purchase count.
- Add precision/recall in the approved purchase window and online conversion test.
- Run shadow/online conversion evaluation after business approval.
