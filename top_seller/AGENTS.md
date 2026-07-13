# Top Seller

## Role

Non-personalized discovery baseline for users without enough intent/history.
Never label this output as "For you".

## Files

- `sql/01_top_seller.sql`: order-count/quantity/revenue view and serving function.
- `run_lab_demo.sql`: maps lab source and prints top 10.

The shared installer imports `sql/01_top_seller.sql`; no extra physical table
is created. `recommendation_platform/demo/04_top_seller_and_reorder.sql`
provides the handoff demo.

## Current technique

Rank by distinct order count, then quantity, then product ID. Only completed,
positive-quantity, active products are eligible. No persistent table is added.

## MVP upgrades

- Add rolling windows and tuned time decay (7/30/90 days).
- Add category/channel/customer-segment Top Seller after source fields exist.
- Decide materialized view/cache strategy from latency/load measurements.
- Add stock, availability and commercial-policy filters.
- Measure CTR/conversion; Top Seller remains baseline for other modules.
