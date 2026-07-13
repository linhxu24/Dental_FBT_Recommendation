\set ON_ERROR_STOP on
\pset pager off
\pset border 2
\pset linestyle unicode
\pset null '(null)'

-- Diagnostic demo for the three recommendation outputs.
-- Only User-CF is directly keyed by customer_id. FBT is keyed by product_id;
-- Multi-behaviour is keyed by session_id. This script never invents a false
-- relationship between independently generated lab datasets.

SELECT customer_id AS customer_id
FROM recommendation.customer_recommendations
WHERE recommendation_type = 'user_cf'
GROUP BY customer_id
HAVING COUNT(*) >= 5
ORDER BY random()
LIMIT 1
\gset demo_

SELECT
    :'demo_customer_id' AS selected_customer_id,
    (SELECT COUNT(*) FROM recommendation.v_order_lines
     WHERE customer_id = :'demo_customer_id') AS matching_order_rows,
    (SELECT COUNT(*) FROM recommendation.v_behaviour_events
     WHERE customer_id = :'demo_customer_id') AS matching_event_rows;

\echo
\echo '======================================================================'
\echo '1. USER-BASED CF - raw Top 5 artifact for the random customer'
\echo '======================================================================'

SELECT
    recommendation_rank AS rank,
    recommended_product_id AS product_id,
    round(recommendation_score, 4) AS score,
    neighbor_support_count AS neighbor_support,
    eligibility_reason,
    model_version
FROM recommendation.customer_recommendations
WHERE customer_id = :'demo_customer_id'
  AND recommendation_type = 'user_cf'
ORDER BY recommendation_rank
LIMIT 5;

\echo
\echo 'User-CF serving output after eligible-product filtering:'

SELECT
    rank, product_id, product_name, round(score, 4) AS score,
    neighbor_support_count AS neighbor_support, eligibility_reason, model_version
FROM recommendation.get_user_cf_recommendations(:'demo_customer_id', 5)
ORDER BY rank;

-- Prefer the user's rank-1 CF candidate as the FBT seed if that product has
-- associations. Otherwise choose a valid independent FBT seed for diagnostics.
WITH preferred AS (
    SELECT cr.recommended_product_id AS product_id, 1 AS priority
    FROM recommendation.customer_recommendations cr
    WHERE cr.customer_id = :'demo_customer_id'
      AND cr.recommendation_rank = 1
      AND EXISTS (
          SELECT 1 FROM recommendation.product_associations pa
          WHERE pa.product_id = cr.recommended_product_id
      )
), fallback AS (
    SELECT product_id, 2 AS priority
    FROM recommendation.product_associations
    GROUP BY product_id
    HAVING COUNT(*) >= 5
    ORDER BY random()
    LIMIT 1
)
SELECT product_id AS fbt_seed_product_id,
       CASE WHEN priority = 1 THEN 'selected User-CF rank 1 product'
            ELSE 'independent FBT seed; lab product IDs do not overlap User-CF'
       END AS fbt_seed_relationship
FROM (
    SELECT * FROM preferred
    UNION ALL
    SELECT * FROM fallback
) candidates
ORDER BY priority
LIMIT 1
\gset demo_

\echo
\echo '======================================================================'
\echo '2. FBT - Top 5 add-on products for the selected seed'
\echo '======================================================================'

SELECT
    :'demo_fbt_seed_product_id' AS seed_product_id,
    :'demo_fbt_seed_relationship' AS relationship_to_customer,
    COALESCE(p.product_name, '(product name unavailable)') AS seed_product_name
FROM (VALUES (1)) input(dummy)
LEFT JOIN recommendation.v_products p
  ON p.product_id = :'demo_fbt_seed_product_id';

SELECT
    row_number() OVER (ORDER BY ranking_score DESC, related_product_id) AS rank,
    related_product_id AS product_id,
    related_product_name AS product_name,
    round(score, 4) AS association_score,
    round(confidence, 4) AS confidence,
    support_order_count AS support_orders,
    round(ranking_score, 4) AS ranking_score
FROM recommendation.get_product_recommendations(
    :'demo_fbt_seed_product_id', 5, 0.15
)
ORDER BY rank;

-- Prefer a real mapped session. If event mapping is empty, use a random source
-- item from the Multi similarity artifact and show raw candidate output.
SELECT COALESCE(
    (SELECT session_id
     FROM recommendation.v_behaviour_events
     WHERE customer_id = :'demo_customer_id'
     ORDER BY event_at DESC
     LIMIT 1),
    (SELECT session_id
     FROM recommendation.v_behaviour_events
     WHERE session_id IS NOT NULL
     ORDER BY random()
     LIMIT 1),
    '__NO_MAPPED_SESSION__'
) AS session_id
\gset demo_

SELECT product_id AS multi_seed_product_id
FROM recommendation.behaviour_item_similarities
GROUP BY product_id
HAVING COUNT(*) >= 5
ORDER BY random()
LIMIT 1
\gset demo_

\echo
\echo '======================================================================'
\echo '3. MULTI-BEHAVIOUR - session serving or raw similarity diagnostics'
\echo '======================================================================'

SELECT
    :'demo_session_id' AS selected_session_id,
    CASE
        WHEN :'demo_session_id' = '__NO_MAPPED_SESSION__'
            THEN 'v_behaviour_events is empty; showing raw similarity artifact below'
        WHEN EXISTS (
            SELECT 1 FROM recommendation.v_behaviour_events
            WHERE session_id = :'demo_session_id'
              AND customer_id = :'demo_customer_id'
        ) THEN 'session belongs to selected customer'
        ELSE 'independent session; not attributed to selected customer'
    END AS session_relationship;

\echo
\echo 'Multi serving output (empty when there is no mapped session/catalog):'

SELECT
    rank, product_id, product_name, round(score, 4) AS score,
    reason_product_id, model_version
FROM recommendation.get_session_recommendations(:'demo_session_id', 5)
ORDER BY rank;

\echo
\echo 'Raw Top 5 Multi item-similarity rows for one diagnostic seed:'

SELECT
    row_number() OVER (
        ORDER BY similarity_score DESC, related_product_id
    ) AS rank,
    product_id AS context_product_id,
    related_product_id AS recommended_product_id,
    round(similarity_score, 4) AS similarity_score,
    support_session_count AS support_sessions,
    model_version
FROM recommendation.behaviour_item_similarities
WHERE product_id = :'demo_multi_seed_product_id'
ORDER BY similarity_score DESC, related_product_id
LIMIT 5;

\echo
\echo 'Interpretation:'
\echo '- User-CF is directly personalized by customer_id.'
\echo '- FBT starts only after a product is selected; it is not keyed by customer_id.'
\echo '- Multi starts from session events; customer attribution requires event customer_id mapping.'
