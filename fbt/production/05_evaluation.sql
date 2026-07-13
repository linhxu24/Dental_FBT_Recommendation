-- ============================================================
-- 05_evaluation.sql
-- NHIEM VU:   Danh gia threshold bang time split ma khong tao bang vat ly.
-- INPUT:      v_order_lines, calc_product_associations(...).
-- OUTPUT:     Function evaluate_thresholds(...) tra ve result set.
-- PHU THUOC:  recommendation_platform/sql/00_source_contract.sql,
--             02_association_engine.sql.
-- TRANG THAI: active
-- ============================================================

DROP FUNCTION IF EXISTS recommendation.evaluate_thresholds(
    timestamptz, integer[], numeric[]
);

CREATE OR REPLACE FUNCTION recommendation.evaluate_thresholds(
    p_cutoff timestamptz,
    p_min_supports integer[] DEFAULT ARRAY[5, 10, 15, 20, 30],
    p_min_confidences numeric[] DEFAULT ARRAY[0.05, 0.10, 0.15, 0.20],
    p_test_end timestamptz DEFAULT 'infinity'::timestamptz
)
RETURNS TABLE (
    min_support integer,
    min_confidence numeric,
    model_hit_rate_at_5 numeric,
    baseline_hit_rate_at_5 numeric,
    delta_vs_baseline numeric,
    model_coverage_at_5 numeric,
    n_test_samples bigint,
    association_count bigint
)
LANGUAGE sql
STABLE
AS $$
    WITH threshold_grid AS (
        SELECT s.min_support, c.min_confidence
        FROM unnest(p_min_supports) AS s(min_support)
        CROSS JOIN unnest(p_min_confidences) AS c(min_confidence)
        WHERE s.min_support > 0 AND c.min_confidence BETWEEN 0 AND 1
    ),
    base_associations AS (
        SELECT *
        FROM recommendation.calc_product_associations(
            (SELECT MIN(ordered_at) FROM recommendation.v_order_lines WHERE is_completed),
            p_cutoff,
            (SELECT MIN(min_support) FROM threshold_grid)
        )
    ),
    train_associations AS (
        SELECT
            tg.min_support,
            tg.min_confidence,
            pa.product_id,
            pa.related_product_id,
            pa.score,
            pa.confidence,
            pa.support_order_count,
            pa.score * pa.confidence * LN(pa.support_order_count + 1) AS ranking_score
        FROM threshold_grid tg
        JOIN base_associations pa
          ON pa.support_order_count >= tg.min_support
         AND pa.confidence >= tg.min_confidence
    ),
    baseline_top5 AS (
        SELECT ol.product_id
        FROM recommendation.v_order_lines ol
        WHERE ol.is_completed
          AND ol.quantity > 0
          AND ol.ordered_at < p_cutoff
        GROUP BY ol.product_id
        ORDER BY COUNT(DISTINCT ol.order_id) DESC, ol.product_id
        LIMIT 5
    ),
    test_basket AS (
        SELECT DISTINCT ol.order_id, ol.product_id
        FROM recommendation.v_order_lines ol
        WHERE ol.is_completed
          AND ol.quantity > 0
          AND ol.ordered_at >= p_cutoff
          AND ol.ordered_at < p_test_end
    ),
    eligible_orders AS (
        SELECT order_id
        FROM test_basket
        GROUP BY order_id
        HAVING COUNT(*) >= 2
    ),
    samples AS (
        SELECT tb.order_id, tb.product_id AS hidden_product
        FROM test_basket tb
        JOIN eligible_orders eo ON eo.order_id = tb.order_id
    ),
    seen_items AS (
        SELECT s.order_id, s.hidden_product, tb.product_id AS seen_product
        FROM samples s
        JOIN test_basket tb
          ON tb.order_id = s.order_id
         AND tb.product_id <> s.hidden_product
    ),
    candidates AS (
        SELECT
            ta.min_support,
            ta.min_confidence,
            si.order_id,
            si.hidden_product,
            ta.related_product_id,
            MAX(ta.ranking_score) AS ranking_score
        FROM seen_items si
        JOIN train_associations ta ON ta.product_id = si.seen_product
        WHERE NOT EXISTS (
            SELECT 1
            FROM seen_items other_seen
            WHERE other_seen.order_id = si.order_id
              AND other_seen.hidden_product = si.hidden_product
              AND other_seen.seen_product = ta.related_product_id
        )
        GROUP BY ta.min_support, ta.min_confidence, si.order_id,
                 si.hidden_product, ta.related_product_id
    ),
    top5 AS (
        SELECT
            *,
            ROW_NUMBER() OVER (
                PARTITION BY min_support, min_confidence, order_id, hidden_product
                ORDER BY ranking_score DESC, related_product_id
            ) AS recommendation_rank
        FROM candidates
    ),
    model_hits AS (
        SELECT
            tg.min_support,
            tg.min_confidence,
            s.order_id,
            s.hidden_product,
            MAX(CASE WHEN top5.related_product_id = s.hidden_product
                     AND top5.recommendation_rank <= 5 THEN 1 ELSE 0 END) AS hit,
            MAX(CASE WHEN top5.recommendation_rank <= 5 THEN 1 ELSE 0 END) AS has_recommendation
        FROM threshold_grid tg
        CROSS JOIN samples s
        LEFT JOIN top5
          ON top5.min_support = tg.min_support
         AND top5.min_confidence = tg.min_confidence
         AND top5.order_id = s.order_id
         AND top5.hidden_product = s.hidden_product
        GROUP BY tg.min_support, tg.min_confidence, s.order_id, s.hidden_product
    ),
    baseline AS (
        SELECT AVG(CASE WHEN s.hidden_product IN (SELECT product_id FROM baseline_top5)
                        THEN 1 ELSE 0 END)::numeric AS hit_rate
        FROM samples s
    ),
    association_stats AS (
        SELECT min_support, min_confidence, COUNT(*) AS association_count
        FROM train_associations
        GROUP BY min_support, min_confidence
    )
    SELECT
        mh.min_support,
        mh.min_confidence,
        ROUND(AVG(mh.hit)::numeric, 4) AS model_hit_rate_at_5,
        ROUND(b.hit_rate, 4) AS baseline_hit_rate_at_5,
        ROUND(AVG(mh.hit)::numeric - b.hit_rate, 4) AS delta_vs_baseline,
        ROUND(AVG(mh.has_recommendation)::numeric, 4) AS model_coverage_at_5,
        COUNT(*) AS n_test_samples,
        COALESCE(ast.association_count, 0) AS association_count
    FROM model_hits mh
    CROSS JOIN baseline b
    LEFT JOIN association_stats ast
      ON ast.min_support = mh.min_support
     AND ast.min_confidence = mh.min_confidence
    GROUP BY mh.min_support, mh.min_confidence, b.hit_rate, ast.association_count
    ORDER BY mh.min_support, mh.min_confidence;
$$;

CREATE OR REPLACE FUNCTION recommendation.evaluate_rolling_windows(
    p_window_count integer DEFAULT 4,
    p_min_support integer DEFAULT 15,
    p_min_confidence numeric DEFAULT 0.15
)
RETURNS TABLE (
    window_number integer,
    train_end timestamptz,
    test_end timestamptz,
    model_hit_rate_at_5 numeric,
    baseline_hit_rate_at_5 numeric,
    delta_vs_baseline numeric,
    model_coverage_at_5 numeric,
    n_test_samples bigint,
    association_count bigint,
    window_passed boolean
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_min timestamptz;
    v_max timestamptz;
    v_span interval;
    v_train_end timestamptz;
    v_test_end timestamptz;
    i integer;
BEGIN
    IF p_window_count < 2 THEN
        RAISE EXCEPTION 'p_window_count must be at least 2';
    END IF;

    SELECT MIN(ordered_at), MAX(ordered_at)
      INTO v_min, v_max
    FROM recommendation.v_order_lines
    WHERE is_completed AND quantity > 0;

    IF v_min IS NULL OR v_max IS NULL OR v_min = v_max THEN
        RETURN;
    END IF;

    v_span := (v_max - v_min) / (p_window_count + 1);
    FOR i IN 1..p_window_count LOOP
        v_train_end := v_min + v_span * i;
        v_test_end := CASE WHEN i = p_window_count THEN v_max + interval '1 microsecond'
                           ELSE v_min + v_span * (i + 1) END;
        RETURN QUERY
        SELECT
            i,
            v_train_end,
            v_test_end,
            e.model_hit_rate_at_5,
            e.baseline_hit_rate_at_5,
            e.delta_vs_baseline,
            e.model_coverage_at_5,
            e.n_test_samples,
            e.association_count,
            e.model_hit_rate_at_5 > e.baseline_hit_rate_at_5
                AND e.model_coverage_at_5 >= 0.80
        FROM recommendation.evaluate_thresholds(
            v_train_end,
            ARRAY[p_min_support],
            ARRAY[p_min_confidence],
            v_test_end
        ) e;
    END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION recommendation.validate_fbt_integrity(
    p_start_date timestamptz,
    p_end_date timestamptz,
    p_min_support integer DEFAULT 15
)
RETURNS TABLE (check_name text, invalid_rows bigint, passed boolean)
LANGUAGE sql
STABLE
AS $$
    WITH associations AS MATERIALIZED (
        SELECT * FROM recommendation.calc_product_associations(
            p_start_date, p_end_date, p_min_support
        )
    ), checks AS (
        SELECT 'null_numeric'::text AS check_name, COUNT(*)::bigint AS invalid_rows
        FROM associations WHERE score IS NULL OR confidence IS NULL OR support_order_count IS NULL
        UNION ALL
        SELECT 'self_pair', COUNT(*) FROM associations WHERE product_id = related_product_id
        UNION ALL
        SELECT 'invalid_confidence', COUNT(*) FROM associations WHERE confidence < 0 OR confidence > 1
        UNION ALL
        SELECT 'support_below_threshold', COUNT(*) FROM associations WHERE support_order_count < p_min_support
        UNION ALL
        SELECT 'duplicate_directional_pair', COUNT(*) FROM (
            SELECT product_id, related_product_id FROM associations
            GROUP BY product_id, related_product_id HAVING COUNT(*) > 1
        ) duplicate_pairs
    )
    SELECT check_name, invalid_rows, invalid_rows = 0
    FROM checks
    ORDER BY check_name;
$$;
