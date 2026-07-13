# Production Recommendation Module

This directory is the production-oriented SQL module. It does not import CSV,
create staging/fact/dimension tables, or modify business tables.

The complete MVP creates exactly four persistent feature tables in schema
`recommendation`:

1. `product_associations`
2. `customer_recommendations`
3. `refresh_runs`
4. `behaviour_item_similarities`

All other objects are views, functions, procedures, indexes, or temporary
tables dropped when a publish transaction commits.

## Deployment order

1. Run `recommendation_platform/sql/install_mvp.sql`.
2. Map the company raw tables with `configure_order_source` and optionally
   `configure_product_source`.
3. Run `SELECT * FROM recommendation.evaluate_thresholds(...)` and choose
   thresholds before the first refresh.
4. Call `recommendation.refresh_fbt_mvp(18,5,0.15,interval '36 hours')`, then register it
   in the company scheduler.

`01_feature_tables.sql` and `03_refresh.sql` are retained for historical lab
compatibility. New integrations must use the platform migration and
`refresh_fbt_mvp`; FBT no longer owns customer-level recommendations.

## Source contract

`v_order_lines` must expose one line per purchased product with:

`order_id`, `product_id`, `customer_id`, `quantity`, `unit_price`,
`ordered_at`, and `is_completed`.

IDs are converted to `text`; this keeps the module compatible with bigint,
UUID, and string identifiers. A source relation that already contains only
valid completed orders can omit `p_completed_col` when calling
`configure_order_source`. A text status column is also supported by passing
the accepted states in `p_completed_values`.

Behaviour events are intentionally not part of this module. They belong to
`multi_behaviour/` and never modify FBT support/confidence/lift or serving rank.

## Lab verification

After `fbt/lab/sql/data_ingestion.sql` has populated the lab database:

```sql
\i fbt/production/run_lab_demo.sql
```

This maps the existing lab tables only for local verification. Do not reuse
the `public.*` mapping in a company database.
