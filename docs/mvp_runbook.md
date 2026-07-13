# Recommendation MVP Runbook

## Scope

Five independent modules are handed over: Top Seller, FBT, User-CF,
Multi-behaviour and Reorder. The feature still owns exactly four physical
tables. Top Seller is a view; Reorder and User-CF share the customer serving
table using separate recommendation types.

## Prerequisites

- Map completed order lines, catalog and behaviour events through configure
  procedures in `recommendation_platform/sql/00_source_contract.sql`.
- Confirm order status, returns/refunds, timezone and eligible-product policy.
- Store PostgreSQL credentials in `.pgpass` or company secret management.
- Approve Reorder horizon and early/late reminder cost before enabling publish.

## Install

```bash
psql -h HOST -p PORT -d DATABASE -v ON_ERROR_STOP=1 \
  -f recommendation_platform/sql/install_mvp.sql
```

The installer is idempotent and also installs Top Seller. Configure adapters
after first install, then run acceptance checks.

## Independent scheduler

```bash
python3 recommendation_platform/tools/run_mvp_jobs.py \
  --host HOST --port PORT --database DATABASE --psql /path/to/psql \
  --algorithms fbt,top_seller,user_cf,multi_behaviour \
  --order-csv PATH_TO_ORDERS.csv \
  --user-cf-evaluation PATH_TO_APPROVED_USER_CF_SUMMARY.json \
  --events-csv PATH_TO_NORMALIZED_EVENTS.csv \
  --multi-evaluation PATH_TO_APPROVED_MULTI_SUMMARY.json
```

Select only the modules intended for that job. A failing/unapproved engine must
not block unrelated engines. To enable Reorder, add `reorder` and pass
`--reorder-business-approved --reorder-horizon-days N`.

Top Seller is a live view and only receives a health/count query. FBT refreshes
in SQL. User-CF, Multi and Reorder build artifacts in Python and publish in an
atomic PostgreSQL transaction.

## Serving

```sql
SELECT * FROM recommendation.get_top_sellers(10);
SELECT * FROM recommendation.get_product_recommendations('PRODUCT_ID', 5, 0.15);
SELECT * FROM recommendation.get_user_cf_recommendations('CUSTOMER_ID', 20);
SELECT * FROM recommendation.get_session_recommendations('SESSION_ID', 5);
SELECT * FROM recommendation.get_reorder_recommendations('CUSTOMER_ID', 5);
```

## Health and acceptance

```sql
SELECT * FROM recommendation.validate_mvp_state();
SELECT * FROM recommendation.v_mvp_health ORDER BY algorithm;
SELECT * FROM recommendation.v_mvp_serving_counts ORDER BY algorithm;
```

Alert on failed/stale runs, empty output after a successful build, source
watermark not advancing, or API/database latency above the approved SLA.

## Rollback

Publish is transactional; failed publish preserves the previous active rows.
Restore a prior approved artifact and rerun its matching publisher. FBT rollback
uses the previous approved parameters/source snapshot. Keep at least seven
approved artifact versions outside the repository.

## Online acceptance

Shadow output first. Then run separate A/B tests per slot and log exposure,
click, add-to-cart and purchase. Offline evidence does not prove conversion or
revenue uplift.
