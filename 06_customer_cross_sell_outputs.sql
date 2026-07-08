-- ============================================================
-- 06_customer_cross_sell_outputs.sql
-- NHIỆM VỤ:   Tạo các output business-level từ dữ liệu order thật:
--             (1) bảng sản phẩm bán chạy,
--             (2) bảng thống kê sản phẩm từng khách hàng thường/ít mua,
--             (3) bảng recommend cross-sell theo từng khách hàng.
-- INPUT:      order_lines, product_catalog, product_associations đã có
--             dữ liệu. product_associations phải được load từ file 03.
-- OUTPUT:     top_selling_products, customer_product_stats,
--             customer_product_segments, customer_recommendations.
-- PHỤ THUỘC:  Chạy sau data_ingestion.sql, 01_schema.sql,
--             02_compute_function_dic.sql, 03_production_load_and_refresh.sql.
-- TRẠNG THÁI: active
-- ============================================================

-- ============================================================
-- 1. Bảng sản phẩm bán chạy nhất trong order
-- ============================================================
DROP TABLE IF EXISTS top_selling_products;
CREATE TABLE top_selling_products AS
SELECT
    ol.product_id,
    pc.product_name,
    COUNT(DISTINCT ol.order_id) AS order_count,
    SUM(ol.quantity) AS total_quantity,
    SUM(ol.quantity * ol.price) AS gross_revenue,
    MIN(ol.created_date) AS first_sold_at,
    MAX(ol.created_date) AS last_sold_at,
    ROW_NUMBER() OVER (
        ORDER BY
            COUNT(DISTINCT ol.order_id) DESC,
            SUM(ol.quantity) DESC,
            SUM(ol.quantity * ol.price) DESC,
            ol.product_id
    ) AS sales_rank
FROM order_lines ol
LEFT JOIN product_catalog pc ON pc.product_id = ol.product_id
GROUP BY ol.product_id, pc.product_name;

ALTER TABLE top_selling_products ADD PRIMARY KEY (product_id);
CREATE INDEX idx_top_selling_products_rank
    ON top_selling_products (sales_rank);


-- ============================================================
-- 2. Với từng khách hàng: thống kê sản phẩm đã mua
-- ============================================================
DROP TABLE IF EXISTS customer_product_stats;
CREATE TABLE customer_product_stats AS
SELECT
    ol.customer_id,
    ol.product_id,
    pc.product_name,
    COUNT(DISTINCT ol.order_id) AS order_count,
    SUM(ol.quantity) AS total_quantity,
    SUM(ol.quantity * ol.price) AS gross_revenue,
    MIN(ol.created_date) AS first_bought_at,
    MAX(ol.created_date) AS last_bought_at
FROM order_lines ol
LEFT JOIN product_catalog pc ON pc.product_id = ol.product_id
GROUP BY ol.customer_id, ol.product_id, pc.product_name;

ALTER TABLE customer_product_stats
    ADD PRIMARY KEY (customer_id, product_id);
CREATE INDEX idx_customer_product_stats_customer
    ON customer_product_stats (customer_id, order_count DESC, total_quantity DESC);
CREATE INDEX idx_customer_product_stats_product
    ON customer_product_stats (product_id);


-- ============================================================
-- 3. Phân loại sản phẩm từng khách hàng: thường mua / ít mua / normal
--
-- frequently_bought:
--   - sản phẩm nằm trong top 20% của khách đó theo order_count/quantity,
--     hoặc được mua từ 2 đơn trở lên.
--
-- rarely_bought:
--   - sản phẩm mới xuất hiện đúng 1 đơn và không nằm trong nhóm top.
--
-- Lưu ý: đây vẫn là cross-sell, không phải reorder. Trường last_bought_at
-- chỉ để backend/demo giải thích lịch sử mua, không dùng để nhắc mua lại.
-- ============================================================
DROP TABLE IF EXISTS customer_product_segments;
CREATE TABLE customer_product_segments AS
WITH ranked AS (
    SELECT
        cps.*,
        ROW_NUMBER() OVER (
            PARTITION BY cps.customer_id
            ORDER BY cps.order_count DESC, cps.total_quantity DESC,
                     cps.gross_revenue DESC, cps.product_id
        ) AS purchase_rank,
        COUNT(*) OVER (PARTITION BY cps.customer_id) AS product_count
    FROM customer_product_stats cps
)
SELECT
    customer_id,
    product_id,
    product_name,
    order_count,
    total_quantity,
    gross_revenue,
    first_bought_at,
    last_bought_at,
    purchase_rank,
    product_count,
    CASE
        WHEN order_count >= 2
          OR purchase_rank <= GREATEST(1, CEIL(product_count * 0.20)::int)
            THEN 'frequently_bought'
        WHEN order_count = 1
            THEN 'rarely_bought'
        ELSE 'normal'
    END AS purchase_segment
FROM ranked;

ALTER TABLE customer_product_segments
    ADD PRIMARY KEY (customer_id, product_id);
CREATE INDEX idx_customer_product_segments_lookup
    ON customer_product_segments (customer_id, purchase_segment, purchase_rank);


-- ============================================================
-- 4. Recommend cross-sell cho từng khách hàng
--
-- Ý tưởng:
--   - Lấy các sản phẩm khách mua thường xuyên làm seed.
--   - Join seed -> product_associations để lấy sản phẩm liên quan.
--   - Không recommend sản phẩm khách đã mua thường xuyên.
--   - Vẫn cho phép recommend sản phẩm khách chưa mua hoặc mới mua ít,
--     vì mục tiêu là tăng basket/volume theo cross-sell.
--
-- recommendation_score:
--   - association_ranking_score = score * confidence * LN(support + 1).
--   - customer_recommendation_score = association_ranking_score
--     * LN(seed_order_count + 1).
-- ============================================================
DROP TABLE IF EXISTS customer_recommendations;
CREATE TABLE customer_recommendations AS
WITH seed_products AS (
    SELECT
        customer_id,
        product_id AS seed_product_id,
        product_name AS seed_product_name,
        order_count AS seed_order_count,
        total_quantity AS seed_total_quantity
    FROM customer_product_segments
    WHERE purchase_segment = 'frequently_bought'
),
candidates AS (
    SELECT
        sp.customer_id,
        pa.related_product_id AS recommended_product_id,
        rpc.product_name AS recommended_product_name,
        sp.seed_product_id AS reason_product_id,
        sp.seed_product_name AS reason_product_name,
        sp.seed_order_count,
        sp.seed_total_quantity,
        pa.score AS association_score,
        pa.confidence,
        pa.support_order_count,
        existing.order_count AS existing_order_count,
        existing.total_quantity AS existing_total_quantity,
        existing.purchase_segment AS existing_purchase_segment,
        (
            pa.score * pa.confidence * LN(pa.support_order_count + 1)
        ) AS association_ranking_score,
        (
            pa.score * pa.confidence * LN(pa.support_order_count + 1)
            * LN(sp.seed_order_count + 1)
        ) AS recommendation_score
    FROM seed_products sp
    JOIN product_associations pa
        ON pa.product_id = sp.seed_product_id
    LEFT JOIN product_catalog rpc
        ON rpc.product_id = pa.related_product_id
    LEFT JOIN customer_product_segments existing
        ON existing.customer_id = sp.customer_id
       AND existing.product_id = pa.related_product_id
    WHERE COALESCE(existing.purchase_segment, 'not_bought') <> 'frequently_bought'
),
ranked AS (
    SELECT
        *,
        ROW_NUMBER() OVER (
            PARTITION BY customer_id, recommended_product_id
            ORDER BY
                recommendation_score DESC,
                confidence DESC,
                support_order_count DESC,
                reason_product_id
        ) AS best_reason_rank
    FROM candidates
),
deduped AS (
    SELECT *
    FROM ranked
    WHERE best_reason_rank = 1
)
SELECT
    customer_id,
    recommended_product_id,
    recommended_product_name,
    reason_product_id,
    reason_product_name,
    ROUND(recommendation_score::numeric, 4) AS recommendation_score,
    ROUND(association_ranking_score::numeric, 4) AS association_ranking_score,
    association_score,
    confidence,
    support_order_count,
    seed_order_count,
    seed_total_quantity,
    COALESCE(existing_order_count, 0) AS existing_order_count,
    COALESCE(existing_total_quantity, 0) AS existing_total_quantity,
    COALESCE(existing_purchase_segment, 'not_bought') AS existing_purchase_segment,
    CASE
        WHEN existing_order_count IS NULL THEN 'new_cross_sell'
        ELSE 'increase_low_purchase'
    END AS recommendation_type,
    ROW_NUMBER() OVER (
        PARTITION BY customer_id
        ORDER BY
            recommendation_score DESC,
            confidence DESC,
            support_order_count DESC,
            recommended_product_id
    ) AS recommendation_rank,
    now() AS updated_at
FROM deduped;

ALTER TABLE customer_recommendations
    ADD PRIMARY KEY (customer_id, recommended_product_id);
CREATE INDEX idx_customer_recommendations_lookup
    ON customer_recommendations (customer_id, recommendation_rank);


-- ============================================================
-- 5. Output kiểm tra nhanh
-- ============================================================
\if :{?suppress_customer_output}
\else
SELECT COUNT(*) AS top_selling_product_count
FROM top_selling_products;

SELECT COUNT(*) AS customer_product_stat_count
FROM customer_product_stats;

SELECT purchase_segment, COUNT(*) AS row_count
FROM customer_product_segments
GROUP BY purchase_segment
ORDER BY purchase_segment;

SELECT COUNT(*) AS customer_recommendation_count
FROM customer_recommendations;

-- Demo: top 5 recommendation cho 5 khách hàng đầu tiên có recommendation.
WITH sample_customers AS (
    SELECT customer_id
    FROM customer_recommendations
    GROUP BY customer_id
    ORDER BY customer_id
    LIMIT 5
)
SELECT
    cr.customer_id,
    cr.recommendation_rank,
    cr.recommended_product_id,
    cr.recommended_product_name,
    cr.recommendation_type,
    cr.recommendation_score,
    cr.reason_product_id,
    cr.reason_product_name,
    cr.association_score,
    cr.confidence,
    cr.support_order_count
FROM customer_recommendations cr
JOIN sample_customers sc ON sc.customer_id = cr.customer_id
WHERE cr.recommendation_rank <= 5
ORDER BY cr.customer_id, cr.recommendation_rank;
\endif
