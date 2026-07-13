CREATE OR REPLACE FUNCTION recommendation.get_user_cf_recommendations(
    p_customer_id text,
    p_top_n integer DEFAULT 20
)
RETURNS TABLE (
    product_id text,
    product_name text,
    image_url text,
    score numeric,
    rank integer,
    neighbor_support_count integer,
    eligibility_reason text,
    model_version text
)
LANGUAGE sql
STABLE
AS $$
    SELECT cr.recommended_product_id, p.product_name, p.image_url,
           cr.recommendation_score, cr.recommendation_rank,
           cr.neighbor_support_count, cr.eligibility_reason, cr.model_version
    FROM recommendation.customer_recommendations cr
    JOIN recommendation.v_eligible_products p
      ON p.product_id = cr.recommended_product_id
    WHERE cr.customer_id = p_customer_id
      AND cr.recommendation_type = 'user_cf'
      AND (cr.expires_at IS NULL OR cr.expires_at > now())
    ORDER BY cr.recommendation_rank, cr.recommended_product_id
    LIMIT GREATEST(p_top_n, 1);
$$;

CREATE OR REPLACE FUNCTION recommendation.get_reorder_recommendations(
    p_customer_id text,
    p_top_n integer DEFAULT 5
)
RETURNS TABLE (
    product_id text,
    product_name text,
    image_url text,
    score numeric,
    rank integer,
    expected_next_purchase_at timestamptz,
    days_until_due numeric,
    average_quantity numeric,
    purchase_count integer,
    model_version text
)
LANGUAGE sql
STABLE
AS $$
    SELECT cr.recommended_product_id, p.product_name, p.image_url,
           cr.recommendation_score, cr.recommendation_rank,
           cr.expected_next_purchase_at, cr.days_until_due,
           cr.average_quantity, cr.purchase_count, cr.model_version
    FROM recommendation.customer_recommendations cr
    JOIN recommendation.v_eligible_products p
      ON p.product_id = cr.recommended_product_id
    WHERE cr.customer_id = p_customer_id
      AND cr.recommendation_type = 'reorder'
      AND (cr.expires_at IS NULL OR cr.expires_at > now())
    ORDER BY cr.recommendation_rank, cr.recommended_product_id
    LIMIT GREATEST(p_top_n, 1);
$$;

CREATE OR REPLACE FUNCTION recommendation.get_session_recommendations(
    p_session_id text,
    p_top_n integer DEFAULT 5,
    p_lookback interval DEFAULT interval '30 minutes',
    p_half_life interval DEFAULT NULL
)
RETURNS TABLE (
    product_id text,
    product_name text,
    image_url text,
    score numeric,
    rank integer,
    reason_product_id text,
    model_version text
)
LANGUAGE sql
STABLE
AS $$
    WITH active_config AS (
        SELECT
            COALESCE(r.parameters -> 'weights', '{}'::jsonb) AS weights,
            COALESCE(
                (r.parameters ->> 'half_life_hours')::numeric,
                24::numeric
            ) AS half_life_hours
        FROM recommendation.behaviour_item_similarities s
        JOIN recommendation.refresh_runs r ON r.refresh_run_id = s.run_id
        ORDER BY s.updated_at DESC
        LIMIT 1
    ), session_bounds AS (
        SELECT MAX(event_at) AS reference_at
        FROM recommendation.v_behaviour_events
        WHERE session_id = p_session_id
    ), context AS (
        SELECT e.product_id,
               SUM((CASE e.event_type
                   WHEN 'search_result_click' THEN COALESCE((c.weights ->> 'search_result_click')::numeric, 1)
                   WHEN 'product_click' THEN COALESCE((c.weights ->> 'product_click')::numeric, 2)
                   WHEN 'product_view' THEN COALESCE((c.weights ->> 'product_view')::numeric, 2)
                   WHEN 'add_to_wishlist' THEN COALESCE((c.weights ->> 'add_to_wishlist')::numeric, 5)
                   WHEN 'add_to_cart' THEN COALESCE((c.weights ->> 'add_to_cart')::numeric, 10)
                   WHEN 'begin_checkout' THEN COALESCE((c.weights ->> 'begin_checkout')::numeric, 12)
                   WHEN 'remove_from_cart' THEN COALESCE((c.weights ->> 'remove_from_cart')::numeric, -5)
                   ELSE 0 END) *
                   POWER(0.5, EXTRACT(EPOCH FROM (b.reference_at - e.event_at)) /
                       GREATEST(EXTRACT(EPOCH FROM COALESCE(
                           p_half_life,
                           make_interval(secs => (c.half_life_hours * 3600)::double precision)
                       )), 1))) AS intent_weight
        FROM recommendation.v_behaviour_events e
        CROSS JOIN session_bounds b
        CROSS JOIN active_config c
        WHERE e.session_id = p_session_id
          AND b.reference_at IS NOT NULL
          AND e.event_at >= b.reference_at - p_lookback
          AND e.event_at <= b.reference_at
          AND e.event_type <> 'purchase'
        GROUP BY e.product_id
    ), candidates AS (
        SELECT s.related_product_id,
               SUM(c.intent_weight * s.similarity_score) AS score,
               (ARRAY_AGG(s.product_id ORDER BY c.intent_weight * s.similarity_score DESC))[1]
                   AS reason_product_id,
               MAX(s.model_version) AS model_version
        FROM context c
        JOIN recommendation.behaviour_item_similarities s
          ON s.product_id = c.product_id
         AND s.expires_at > now()
        WHERE c.intent_weight > 0
          AND NOT EXISTS (
              SELECT 1 FROM context seen WHERE seen.product_id = s.related_product_id
          )
        GROUP BY s.related_product_id
    ), ranked AS (
        SELECT c.*,
               ROW_NUMBER() OVER (ORDER BY c.score DESC, c.related_product_id) AS rank
        FROM candidates c
        JOIN recommendation.v_eligible_products p
          ON p.product_id = c.related_product_id
        WHERE c.score > 0
    )
    SELECT r.related_product_id, p.product_name, p.image_url,
           ROUND(r.score::numeric, 6), r.rank::integer,
           r.reason_product_id, r.model_version
    FROM ranked r
    JOIN recommendation.v_eligible_products p ON p.product_id = r.related_product_id
    WHERE r.rank <= GREATEST(p_top_n, 1)
    ORDER BY r.rank;
$$;

CREATE OR REPLACE VIEW recommendation.v_mvp_health AS
WITH latest AS (
    SELECT DISTINCT ON (algorithm)
           algorithm, refresh_run_id, model_version, status,
           started_at, finished_at, source_watermark, metrics, error_message
    FROM recommendation.refresh_runs
    ORDER BY algorithm, started_at DESC
)
SELECT *,
       CASE
           WHEN status <> 'succeeded' THEN 'unhealthy'
           WHEN finished_at < now() - interval '36 hours' THEN 'stale'
           ELSE 'healthy'
       END AS health
FROM latest;

CREATE OR REPLACE VIEW recommendation.v_mvp_serving_counts AS
SELECT 'fbt'::text AS algorithm, COUNT(*)::bigint AS row_count,
       MAX(updated_at) AS latest_update, MIN(expires_at) AS earliest_expiry
FROM recommendation.product_associations
UNION ALL
SELECT 'user_cf', COUNT(*), MAX(updated_at), MIN(expires_at)
FROM recommendation.customer_recommendations
WHERE recommendation_type = 'user_cf'
UNION ALL
SELECT 'reorder', COUNT(*), MAX(updated_at), MIN(expires_at)
FROM recommendation.customer_recommendations
WHERE recommendation_type = 'reorder'
UNION ALL
SELECT 'multi_behaviour', COUNT(*), MAX(updated_at), MIN(expires_at)
FROM recommendation.behaviour_item_similarities
UNION ALL
SELECT 'top_seller', COUNT(*), MAX(last_sold_at), NULL::timestamptz
FROM recommendation.v_top_selling_products;
