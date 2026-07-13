# Personalized User-CF

## MVP path

The module now includes profile-evidence eligibility, batch-neighbor caching,
a quality-gated artifact builder and atomic PostgreSQL publisher. The research
POC commands below remain useful for evaluation.

```bash
PYTHONPATH=personalized_cf/src python3 \
  personalized_cf/scripts/build_mvp_artifact.py \
  --input data/synthetic_user_cf/transactions.csv \
  --evaluation-summary output/evaluation/synthetic_user_cf/evaluation_summary.json

psql -v model_version=VERSION -f personalized_cf/sql/publish_mvp.sql
```

Use company input/evaluation paths for deployment. A failed quality gate blocks
artifact creation.

This module is a proof of concept for personalized recommendation using
User-based Collaborative Filtering. It runs independently from FBT and does
not create production tables, APIs, schedulers, or fallback behavior.

## Scope

The POC answers four questions:

1. Can user similarity be calculated from the current transaction data?
2. Which KNN parameters work best on a temporal holdout?
3. Does User-CF beat a popularity baseline?
4. Can top-N recommendations be generated without recommending seen items?

## Data contract

The CSV loader requires:

```text
order_id, customer_id, product_id, quantity, created_date
```

`product_name` is optional and is used only for readable sample output.
Rows with missing IDs/timestamps or non-positive quantity are excluded.

## Run tests

From the project root:

```bash
PYTHONPATH=personalized_cf/src \
python3 -m pytest personalized_cf/tests -q
```

## Run the POC

```bash
PYTHONPATH=personalized_cf/src \
python3 -m personalized_cf \
  --input data/data_2026.csv \
  --output personalized_cf/artifacts/latest \
  --top-k 5 \
  --output-top-n 20
```

The sweep compares binary and recency-weighted interactions, K values
`10, 20, 50, 100`, and minimum common-product thresholds `1, 2`.

## Artifacts

```text
artifacts/latest/summary.json
artifacts/latest/evaluation_results.csv
artifacts/latest/recommendations.csv
artifacts/latest/sample_recommendations.csv
```

- `summary.json`: dataset statistics, selected config, quality gate and metrics.
- `evaluation_results.csv`: all parameter combinations versus popularity.
- `recommendations.csv`: POC top-N output for eligible users.
- `sample_recommendations.csv`: readable sample with product names.

`recommendations.csv` is a lab artifact, not a production serving table.

Inspect the selected configuration and a user's top recommendations:

```bash
python3 personalized_cf/scripts/inspect_results.py --user-id 10036 --top-n 5
```

## Evaluation protocol

Orders are split by one global 80/20 time cutoff. Every training interaction
is earlier than every test interaction. A user is eligible when they have at
least two distinct training products and also occur after the cutoff. Only
test products that the user had not purchased before are evaluated because
this module is cross-sell, not reorder.

Metrics are Hit-rate@K, Recall@K, NDCG@K, user coverage and catalog coverage.
The POC passes only when User-CF has higher NDCG than popularity, non-lower
Recall, and non-zero recommendation coverage.

Current clean global-time-split result is `not_passed`: the best User-CF model
has NDCG@5 `0.11276` versus popularity `0.11404`, and Recall@5 `0.07375`
versus `0.07598`. Catalog coverage is higher (`0.09156` versus `0.03290`),
but diversity alone is not enough to promote the POC to MVP.

An unknown or insufficient-history user receives no row from this module.
FBT remains a separate application feature and is never invoked as User-CF
fallback.
