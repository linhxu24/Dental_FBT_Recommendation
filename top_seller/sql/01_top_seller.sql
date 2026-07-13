-- ============================================================
-- 01_top_seller.sql
-- NHIEM VU:   Tao output Top Seller doc lap, khong gan nhan personalized.
-- INPUT:      recommendation.v_order_lines, recommendation.v_products.
-- OUTPUT:     recommendation.v_top_selling_products va get_top_sellers().
-- PHU THUOC:  recommendation_platform/sql/00_source_contract.sql.
-- TRANG THAI: POC/serving baseline - chua co category va time-decay tuning.
-- ============================================================

CREATE OR REPLACE VIEW recommendation.v_top_selling_products AS
SELECT
    ol.product_id,
    COALESCE(p.product_name, ol.product_id) AS product_name,
    p.image_url,
    COUNT(DISTINCT ol.order_id) AS order_count,
    SUM(ol.quantity) AS total_quantity,
    SUM(ol.quantity * COALESCE(ol.unit_price, 0)) AS gross_revenue,
    ROW_NUMBER() OVER (
        ORDER BY COUNT(DISTINCT ol.order_id) DESC,
                 SUM(ol.quantity) DESC,
                 ol.product_id
    ) AS sales_rank,
    MAX(ol.ordered_at) AS last_sold_at
FROM recommendation.v_order_lines ol
JOIN recommendation.v_eligible_products p ON p.product_id = ol.product_id
WHERE ol.is_completed
  AND ol.quantity > 0
  AND ol.product_id IS NOT NULL
GROUP BY ol.product_id, p.product_name, p.image_url;

CREATE OR REPLACE FUNCTION recommendation.get_top_sellers(
    p_top_n integer DEFAULT 10
)
RETURNS SETOF recommendation.v_top_selling_products
LANGUAGE sql
STABLE
AS $$
    SELECT *
    FROM recommendation.v_top_selling_products
    ORDER BY sales_rank
    LIMIT GREATEST(p_top_n, 1);
$$;
