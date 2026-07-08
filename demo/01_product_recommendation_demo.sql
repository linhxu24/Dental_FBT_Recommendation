-- ============================================================
-- 01_product_recommendation_demo.sql
-- NHIỆM VỤ:   Demo chọn 1 sản phẩm và so sánh top-5 FBT từ bảng
--             product_associations với baseline top-5 bán chạy toàn sàn.
-- INPUT:      Schema mock_data đã có product_associations, product_catalog,
--             orders, order_items. Chạy sau 03_production_load_and_refresh.sql.
-- OUTPUT:     3 bảng kết quả để trình bày stakeholder.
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

-- 1) Sản phẩm đầu vào mà khách đang xem/thêm vào giỏ.
SELECT
    pc.product_id,
    pc.product_name,
    pc.category
FROM product_catalog pc
WHERE pc.product_id = :product_id;

-- 2) Top-5 gợi ý từ bảng product_associations.
--    Đây là kết quả model FBT: theo ngữ cảnh sản phẩm đang mua.
SELECT
    ROW_NUMBER() OVER (
        ORDER BY pa.score DESC,
                 pa.confidence DESC,
                 pa.support_order_count DESC,
                 pa.related_product_id
    ) AS rank,
    pa.related_product_id,
    pc.product_name AS recommended_product,
    pc.category,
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
LIMIT 5;

-- 3) Baseline top-5 bán chạy toàn sàn.
--    Loại sản phẩm đầu vào để tránh gợi ý lại chính sản phẩm khách đang mua.
SELECT
    ROW_NUMBER() OVER (
        ORDER BY COUNT(DISTINCT oi.order_id) DESC,
                 oi.product_id
    ) AS rank,
    oi.product_id,
    pc.product_name AS baseline_product,
    pc.category,
    COUNT(DISTINCT oi.order_id) AS global_order_count
FROM order_items oi
JOIN product_catalog pc ON pc.product_id = oi.product_id
WHERE oi.product_id <> :product_id
GROUP BY oi.product_id, pc.product_name, pc.category
ORDER BY global_order_count DESC, oi.product_id
LIMIT 5;

-- 4) Bảng so sánh cạnh nhau: FBT vs baseline.
WITH model_top5 AS (
    SELECT
        ROW_NUMBER() OVER (
            ORDER BY pa.score DESC,
                     pa.confidence DESC,
                     pa.support_order_count DESC,
                     pa.related_product_id
        ) AS rank,
        pc.product_name AS model_product,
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
        pc.product_name AS baseline_product,
        COUNT(DISTINCT oi.order_id) AS global_order_count
    FROM order_items oi
    JOIN product_catalog pc ON pc.product_id = oi.product_id
    WHERE oi.product_id <> :product_id
    GROUP BY oi.product_id, pc.product_name
    ORDER BY global_order_count DESC, oi.product_id
    LIMIT 5
)
SELECT
    m.rank,
    m.model_product AS fbt_recommendation,
    m.score,
    m.confidence,
    m.support_order_count,
    b.baseline_product AS baseline_top_seller,
    b.global_order_count
FROM model_top5 m
JOIN baseline_top5 b ON b.rank = m.rank
ORDER BY m.rank;
