\set ON_ERROR_STOP on
\pset pager off

\echo 'Top Seller - discovery baseline'
SELECT * FROM recommendation.get_top_sellers(10);

SELECT customer_id AS demo_reorder_customer
FROM recommendation.customer_recommendations
WHERE recommendation_type = 'reorder'
ORDER BY customer_id
LIMIT 1
\gset

\if :{?demo_reorder_customer}
\echo 'Reorder Top 5 for customer' :demo_reorder_customer
SELECT *
FROM recommendation.get_reorder_recommendations(:'demo_reorder_customer', 5);
\else
\echo 'No active reorder artifact. Run evaluation or approved publish first.'
\endif
