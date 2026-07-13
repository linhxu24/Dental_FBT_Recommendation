-- ============================================================
-- 03_refresh.sql
-- NHIEM VU:   Refresh atomically hai output recommendation tu raw source.
-- INPUT:      v_order_lines, calc_product_associations, ba bang feature.
-- OUTPUT:     Procedure refresh_all(...).
-- PHU THUOC:  00, 01_feature_tables.sql, 02_association_engine.sql.
-- TRANG THAI: active
-- ============================================================

CREATE OR REPLACE PROCEDURE recommendation.refresh_all(
    p_window_months      integer DEFAULT 18,
    p_min_support        integer DEFAULT 15,
    p_min_confidence     numeric DEFAULT 0.20,
    p_top_n_per_customer integer DEFAULT 20
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_started_at timestamptz := clock_timestamp();
    v_window_start timestamptz;
    v_window_end timestamptz;
    v_source_order_count bigint;
    v_association_count bigint;
    v_customer_reco_count bigint;
BEGIN
    IF p_window_months < 1 THEN
        RAISE EXCEPTION 'p_window_months must be at least 1';
    END IF;
    IF p_min_support < 1 THEN
        RAISE EXCEPTION 'p_min_support must be positive';
    END IF;
    IF p_min_confidence < 0 OR p_min_confidence > 1 THEN
        RAISE EXCEPTION 'p_min_confidence must be between 0 and 1';
    END IF;
    IF p_top_n_per_customer < 1 THEN
        RAISE EXCEPTION 'p_top_n_per_customer must be positive';
    END IF;

    -- Chan hai scheduler/job chay dong thoi tren cung mot database.
    IF NOT pg_try_advisory_xact_lock(hashtext('recommendation.refresh_all')) THEN
        RAISE EXCEPTION 'recommendation refresh is already running';
    END IF;

    SELECT
        MAX(ordered_at),
        COUNT(DISTINCT order_id)
    INTO v_window_end, v_source_order_count
    FROM recommendation.v_order_lines
    WHERE is_completed
      AND quantity > 0
      AND order_id IS NOT NULL
      AND product_id IS NOT NULL;

    IF v_window_end IS NULL OR v_source_order_count = 0 THEN
        RAISE EXCEPTION
            'No valid orders found. Configure recommendation.v_order_lines before refresh.';
    END IF;

    v_window_end := v_window_end + interval '1 microsecond';
    v_window_start := v_window_end - make_interval(months => p_window_months);

    CREATE TEMP TABLE tmp_associations (
        product_id text NOT NULL,
        related_product_id text NOT NULL,
        score numeric NOT NULL,
        confidence numeric NOT NULL,
        support_order_count integer NOT NULL,
        PRIMARY KEY (product_id, related_product_id)
    ) ON COMMIT DROP;

    INSERT INTO tmp_associations
        (product_id, related_product_id, score, confidence, support_order_count)
    SELECT
        product_id, related_product_id, score, confidence, support_order_count
    FROM recommendation.calc_product_associations(
        v_window_start,
        v_window_end,
        p_min_support
    )
    WHERE confidence >= p_min_confidence;

    SELECT COUNT(*) INTO v_association_count FROM tmp_associations;

    -- Khong xoa output dang phuc vu API neu source/nguong tao ra zero pair.
    IF v_association_count = 0 THEN
        RAISE EXCEPTION
            'Refresh stopped: zero associations for window [% - %). Check source or thresholds.',
            v_window_start, v_window_end;
    END IF;

    -- Upsert/delete trong mot transaction. Reader dang chay thay snapshot cu;
    -- reader bat dau sau commit thay snapshot moi hoan chinh.
    INSERT INTO recommendation.product_associations AS target
        (product_id, related_product_id, score, confidence, support_order_count, updated_at)
    SELECT
        product_id, related_product_id, score, confidence, support_order_count, v_started_at
    FROM tmp_associations
    ON CONFLICT (product_id, related_product_id) DO UPDATE
    SET
        score = EXCLUDED.score,
        confidence = EXCLUDED.confidence,
        support_order_count = EXCLUDED.support_order_count,
        updated_at = EXCLUDED.updated_at;

    DELETE FROM recommendation.product_associations target
    WHERE NOT EXISTS (
        SELECT 1
        FROM tmp_associations source
        WHERE source.product_id = target.product_id
          AND source.related_product_id = target.related_product_id
    );

    CREATE TEMP TABLE tmp_customer_recommendations (
        customer_id text NOT NULL,
        recommended_product_id text NOT NULL,
        reason_product_id text NOT NULL,
        recommendation_score numeric NOT NULL,
        association_score numeric NOT NULL,
        confidence numeric NOT NULL,
        support_order_count integer NOT NULL,
        recommendation_type text NOT NULL,
        recommendation_rank integer NOT NULL,
        PRIMARY KEY (customer_id, recommended_product_id)
    ) ON COMMIT DROP;

    INSERT INTO tmp_customer_recommendations
    WITH customer_products AS (
        SELECT
            ol.customer_id,
            ol.product_id,
            COUNT(DISTINCT ol.order_id)::integer AS order_count,
            SUM(ol.quantity) AS total_quantity,
            ROW_NUMBER() OVER (
                PARTITION BY ol.customer_id
                ORDER BY COUNT(DISTINCT ol.order_id) DESC, SUM(ol.quantity) DESC, ol.product_id
            ) AS purchase_rank,
            COUNT(*) OVER (PARTITION BY ol.customer_id) AS product_count
        FROM recommendation.v_order_lines ol
        WHERE ol.is_completed
          AND ol.quantity > 0
          AND ol.ordered_at >= v_window_start
          AND ol.ordered_at < v_window_end
          AND ol.customer_id IS NOT NULL
          AND ol.product_id IS NOT NULL
        GROUP BY ol.customer_id, ol.product_id
    ),
    customer_segments AS (
        SELECT
            *,
            CASE
                WHEN order_count >= 2
                  OR purchase_rank <= GREATEST(1, CEIL(product_count * 0.20)::integer)
                    THEN 'frequently_bought'
                WHEN order_count = 1 THEN 'rarely_bought'
                ELSE 'normal'
            END AS purchase_segment
        FROM customer_products
    ),
    candidates AS (
        SELECT
            seed.customer_id,
            association.related_product_id AS recommended_product_id,
            seed.product_id AS reason_product_id,
            association.score * association.confidence
                * LN(association.support_order_count + 1) AS association_score,
            association.score * association.confidence
                * LN(association.support_order_count + 1)
                * LN(seed.order_count + 1) AS recommendation_score,
            association.confidence,
            association.support_order_count,
            CASE
                WHEN existing.product_id IS NULL THEN 'new_cross_sell'
                ELSE 'increase_low_purchase'
            END AS recommendation_type
        FROM customer_segments seed
        JOIN tmp_associations association
          ON association.product_id = seed.product_id
        LEFT JOIN customer_segments existing
          ON existing.customer_id = seed.customer_id
         AND existing.product_id = association.related_product_id
        WHERE seed.purchase_segment = 'frequently_bought'
          AND COALESCE(existing.purchase_segment, 'not_bought') <> 'frequently_bought'
    ),
    best_reason AS (
        SELECT
            *,
            ROW_NUMBER() OVER (
                PARTITION BY customer_id, recommended_product_id
                ORDER BY recommendation_score DESC, confidence DESC,
                         support_order_count DESC, reason_product_id
            ) AS reason_rank
        FROM candidates
    ),
    final_rank AS (
        SELECT
            *,
            ROW_NUMBER() OVER (
                PARTITION BY customer_id
                ORDER BY recommendation_score DESC, confidence DESC,
                         support_order_count DESC, recommended_product_id
            ) AS recommendation_rank
        FROM best_reason
        WHERE reason_rank = 1
    )
    SELECT
        customer_id,
        recommended_product_id,
        reason_product_id,
        ROUND(recommendation_score::numeric, 4),
        ROUND(association_score::numeric, 4),
        confidence,
        support_order_count,
        recommendation_type,
        recommendation_rank::integer
    FROM final_rank
    WHERE recommendation_rank <= p_top_n_per_customer;

    INSERT INTO recommendation.customer_recommendations AS target
        (customer_id, recommended_product_id, reason_product_id,
         recommendation_score, association_score, confidence,
         support_order_count, recommendation_type, recommendation_rank, updated_at)
    SELECT
        customer_id, recommended_product_id, reason_product_id,
        recommendation_score, association_score, confidence,
        support_order_count, recommendation_type, recommendation_rank, v_started_at
    FROM tmp_customer_recommendations
    ON CONFLICT (customer_id, recommended_product_id) DO UPDATE
    SET
        reason_product_id = EXCLUDED.reason_product_id,
        recommendation_score = EXCLUDED.recommendation_score,
        association_score = EXCLUDED.association_score,
        confidence = EXCLUDED.confidence,
        support_order_count = EXCLUDED.support_order_count,
        recommendation_type = EXCLUDED.recommendation_type,
        recommendation_rank = EXCLUDED.recommendation_rank,
        updated_at = EXCLUDED.updated_at;

    DELETE FROM recommendation.customer_recommendations target
    WHERE NOT EXISTS (
        SELECT 1
        FROM tmp_customer_recommendations source
        WHERE source.customer_id = target.customer_id
          AND source.recommended_product_id = target.recommended_product_id
    );

    SELECT COUNT(*) INTO v_customer_reco_count
    FROM tmp_customer_recommendations;

    INSERT INTO recommendation.refresh_runs (
        started_at, finished_at, window_start, window_end,
        min_support, min_confidence, top_n_per_customer,
        source_order_count, association_count, customer_reco_count
    ) VALUES (
        v_started_at, clock_timestamp(), v_window_start, v_window_end,
        p_min_support, p_min_confidence, p_top_n_per_customer,
        v_source_order_count, v_association_count, v_customer_reco_count
    );
END;
$$;
