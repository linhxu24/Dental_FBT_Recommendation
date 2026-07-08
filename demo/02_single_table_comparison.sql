-- ============================================================
-- 02_single_table_comparison.sql
-- NHIỆM VỤ:   Demo gọn: chọn 1 sản phẩm và in 1 bảng so sánh FBT
--             với baseline top-5 bán chạy toàn sàn.
-- INPUT:      Schema mock_data đã có product_associations, product_catalog,
--             orders, order_items. Chạy sau 03_production_load_and_refresh.sql.
-- OUTPUT:     1 bảng duy nhất để trình bày stakeholder.
-- PHỤ THUỘC:  mock_data/00_create_mock_data.sql, 01_schema.sql,
--             02_compute_function_dic.sql, 03_production_load_and_refresh.sql.
-- TRẠNG THÁI: active
-- ============================================================

SET search_path TO mock_data, public;

-- Đổi product_id ở đây để demo sản phẩm khác.
-- 101 = Composite resin universal
-- 201 = Dental needle 30G
-- 301 = Endodontic file set
-- 401 = Impression material VPS
\set product_id 101

WITH input_product AS (
    SELECT product_id, product_name
    FROM product_catalog
    WHERE product_id = :product_id
),
model_top5 AS (
    SELECT
        ROW_NUMBER() OVER (
            ORDER BY pa.score DESC,
                     pa.confidence DESC,
                     pa.support_order_count DESC,
                     pa.related_product_id
        ) AS rank,
        pc.product_name AS fbt_recommendation,
        pa.score,
        pa.confidence,
        pa.support_order_count
    FROM product_associations pa
    JOIN product_catalog pc ON pc.product_id = pa.related_product_id
    WHERE pa.product_id = :product_id
    ORDER BY
        pa.score DESC,
        pa.confidence DESC,
        pa.support_order_count DESC,
        pa.related_product_id
    LIMIT 5
),
baseline_top5 AS (
    SELECT
        ROW_NUMBER() OVER (
            ORDER BY COUNT(DISTINCT oi.order_id) DESC,
                     oi.product_id
        ) AS rank,
        pc.product_name AS baseline_top_seller,
        COUNT(DISTINCT oi.order_id) AS global_order_count
    FROM order_items oi
    JOIN product_catalog pc ON pc.product_id = oi.product_id
    WHERE oi.product_id <> :product_id
    GROUP BY oi.product_id, pc.product_name
    ORDER BY global_order_count DESC, oi.product_id
    LIMIT 5
)
SELECT
    ip.product_name AS selected_product,
    m.rank,
    m.fbt_recommendation,
    m.score,
    m.confidence,
    m.support_order_count,
    b.baseline_top_seller,
    b.global_order_count
FROM model_top5 m
JOIN baseline_top5 b ON b.rank = m.rank
CROSS JOIN input_product ip
ORDER BY m.rank;
