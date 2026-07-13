-- ============================================================
-- 04_serving_queries.sql
-- NHIEM VU:   Cung cap view business va function query cho API.
-- INPUT:      Source views, product_associations, customer_recommendations.
-- OUTPUT:     Cac view doc-only va function FBT khong dung behaviour signal.
-- PHU THUOC:  recommendation_platform/sql/00_source_contract.sql,
--             01_feature_tables.sql, 03_refresh.sql.
-- TRANG THAI: active
-- ============================================================

CREATE OR REPLACE VIEW recommendation.v_customer_product_profile AS
WITH customer_products AS (
    SELECT
        ol.customer_id,
        ol.product_id,
        COUNT(DISTINCT ol.order_id)::integer AS order_count,
        SUM(ol.quantity) AS total_quantity,
        SUM(ol.quantity * COALESCE(ol.unit_price, 0)) AS gross_revenue,
        MIN(ol.ordered_at) AS first_bought_at,
        MAX(ol.ordered_at) AS last_bought_at,
        ROW_NUMBER() OVER (
            PARTITION BY ol.customer_id
            ORDER BY COUNT(DISTINCT ol.order_id) DESC, SUM(ol.quantity) DESC,
                     ol.product_id
        ) AS purchase_rank,
        COUNT(*) OVER (PARTITION BY ol.customer_id) AS product_count
    FROM recommendation.v_order_lines ol
    WHERE ol.is_completed
      AND ol.quantity > 0
      AND ol.customer_id IS NOT NULL
      AND ol.product_id IS NOT NULL
    GROUP BY ol.customer_id, ol.product_id
)
SELECT
    cp.customer_id,
    cp.product_id,
    COALESCE(p.product_name, cp.product_id) AS product_name,
    cp.order_count,
    cp.total_quantity,
    cp.gross_revenue,
    cp.first_bought_at,
    cp.last_bought_at,
    cp.purchase_rank,
    CASE
        WHEN cp.order_count >= 2
          OR cp.purchase_rank <= GREATEST(1, CEIL(cp.product_count * 0.20)::integer)
            THEN 'frequently_bought'
        WHEN cp.order_count = 1 THEN 'rarely_bought'
        ELSE 'normal'
    END AS purchase_segment
FROM customer_products cp
LEFT JOIN recommendation.v_products p ON p.product_id = cp.product_id;

CREATE OR REPLACE VIEW recommendation.v_product_association_details AS
SELECT
    pa.product_id,
    COALESCE(seed.product_name, pa.product_id) AS product_name,
    pa.related_product_id,
    COALESCE(target.product_name, pa.related_product_id) AS related_product_name,
    target.image_url AS related_product_image_url,
    pa.score,
    pa.confidence,
    pa.support_order_count,
    ROUND((pa.score * pa.confidence * LN(pa.support_order_count + 1))::numeric, 4)
        AS association_ranking_score,
    pa.updated_at
FROM recommendation.product_associations pa
LEFT JOIN recommendation.v_products seed ON seed.product_id = pa.product_id
LEFT JOIN recommendation.v_products target ON target.product_id = pa.related_product_id;

CREATE OR REPLACE VIEW recommendation.v_customer_recommendation_details AS
SELECT
    cr.customer_id,
    cr.recommended_product_id,
    COALESCE(target.product_name, cr.recommended_product_id) AS recommended_product_name,
    target.image_url AS recommended_product_image_url,
    cr.reason_product_id,
    COALESCE(seed.product_name, cr.reason_product_id) AS reason_product_name,
    cr.recommendation_score,
    cr.association_score,
    cr.confidence,
    cr.support_order_count,
    cr.recommendation_type,
    cr.recommendation_rank,
    cr.updated_at
FROM recommendation.customer_recommendations cr
LEFT JOIN recommendation.v_products target ON target.product_id = cr.recommended_product_id
LEFT JOIN recommendation.v_products seed ON seed.product_id = cr.reason_product_id;

-- Migration cleanup: ban cu co view boost trong FBT. Behaviour nay da duoc
-- tach sang module multi_behaviour, nen xoa signature va source adapter cu.
DROP FUNCTION IF EXISTS recommendation.get_customer_recommendations(
    text, integer, interval
);
DROP PROCEDURE IF EXISTS recommendation.configure_product_view_source(
    regclass, name, name, name
);
DROP VIEW IF EXISTS recommendation.v_product_views;

CREATE OR REPLACE FUNCTION recommendation.get_customer_recommendations(
    p_customer_id text,
    p_top_n integer DEFAULT 5
)
RETURNS TABLE (
    recommended_product_id text,
    recommended_product_name text,
    reason_product_id text,
    reason_product_name text,
    recommendation_score numeric,
    association_score numeric,
    recommendation_type text,
    confidence numeric,
    support_order_count integer
)
LANGUAGE sql
STABLE
AS $$
    SELECT
        cr.recommended_product_id,
        COALESCE(target.product_name, cr.recommended_product_id),
        cr.reason_product_id,
        COALESCE(seed.product_name, cr.reason_product_id),
        cr.recommendation_score,
        cr.association_score,
        cr.recommendation_type,
        cr.confidence,
        cr.support_order_count
    FROM recommendation.customer_recommendations cr
    LEFT JOIN recommendation.v_products target
      ON target.product_id = cr.recommended_product_id
    LEFT JOIN recommendation.v_products seed
      ON seed.product_id = cr.reason_product_id
    WHERE cr.customer_id = p_customer_id
    ORDER BY cr.recommendation_rank, cr.recommended_product_id
    LIMIT GREATEST(p_top_n, 1);
$$;

-- Query page san pham/gio hang co the goi view nay theo product_id.
CREATE OR REPLACE FUNCTION recommendation.get_product_recommendations(
    p_product_id text,
    p_top_n integer DEFAULT 5,
    p_min_confidence numeric DEFAULT 0
)
RETURNS TABLE (
    related_product_id text,
    related_product_name text,
    image_url text,
    score numeric,
    confidence numeric,
    support_order_count integer,
    ranking_score numeric
)
LANGUAGE sql
STABLE
AS $$
    SELECT
        pa.related_product_id,
        COALESCE(p.product_name, pa.related_product_id),
        p.image_url,
        pa.score,
        pa.confidence,
        pa.support_order_count,
        ROUND((pa.score * pa.confidence * LN(pa.support_order_count + 1))::numeric, 4)
    FROM recommendation.product_associations pa
    JOIN recommendation.v_eligible_products p ON p.product_id = pa.related_product_id
    WHERE pa.product_id = p_product_id
      AND pa.confidence >= p_min_confidence
      AND (pa.expires_at IS NULL OR pa.expires_at > now())
    ORDER BY
        pa.score * pa.confidence * LN(pa.support_order_count + 1) DESC,
        pa.score DESC, pa.confidence DESC, pa.support_order_count DESC,
        pa.related_product_id
    LIMIT GREATEST(p_top_n, 1);
$$;
