-- ============================================================
-- demo/03_customer_level_readable_demo.sql
-- NHIỆM VỤ:   In output demo dễ đọc cho stakeholder:
--             (1) top sản phẩm bán chạy,
--             (2) top cặp sản phẩm đi chung,
--             (3) customer-level frequently/rarely/recommendations.
-- INPUT:      top_selling_products, product_associations,
--             customer_product_segments, customer_recommendations,
--             evaluation_min_support_results.
-- OUTPUT:     Chỉ SELECT bảng demo, không tạo/sửa dữ liệu.
-- PHỤ THUỘC:  Chạy sau run_real_data_customer_demo.sql hoặc sau file 06.
-- TRẠNG THÁI: active
-- ============================================================

\pset border 2
\pset null '(null)'
\x off

\echo ''
\echo '================ SUMMARY ================'
SELECT
    (SELECT COUNT(*) FROM orders) AS total_orders,
    (SELECT COUNT(*) FROM order_lines) AS total_order_lines,
    (SELECT COUNT(*) FROM top_selling_products) AS total_products,
    (SELECT COUNT(*) FROM product_associations) AS product_association_pairs,
    (SELECT COUNT(DISTINCT customer_id) FROM customer_product_stats) AS total_customers,
    (SELECT COUNT(*) FROM customer_recommendations) AS customer_recommendations;

\echo ''
\echo '================ EVALUATION SUMMARY ================'
SELECT
    min_support,
    min_confidence,
    model_hit_rate_at_5 AS model_hr5,
    baseline_hit_rate_at_5 AS baseline_hr5,
    delta_vs_baseline AS delta,
    model_coverage_at_5 AS coverage,
    association_count AS pairs
FROM evaluation_min_support_results
ORDER BY model_hit_rate_at_5 DESC, model_coverage_at_5 DESC,
         min_support DESC, min_confidence DESC
LIMIT 10;

\echo ''
\echo '================ 1) TOP 10 SAN PHAM BAN CHAY ================'
SELECT
    sales_rank AS rank,
    product_id,
    LEFT(product_name, 56) AS product_name,
    order_count,
    total_quantity::numeric(18, 2) AS qty
FROM top_selling_products
ORDER BY sales_rank
LIMIT 10;

\echo ''
\echo '================ 2) TOP 10 CAP SAN PHAM DI CHUNG ================'
SELECT
    ROW_NUMBER() OVER (
        ORDER BY pa.support_order_count DESC, pa.score DESC,
                 pa.confidence DESC, pa.product_id, pa.related_product_id
    ) AS rank,
    pa.product_id AS product_a_id,
    LEFT(pc.product_name, 42) AS product_a,
    pa.related_product_id AS product_b_id,
    LEFT(rpc.product_name, 42) AS product_b,
    pa.score,
    pa.confidence,
    pa.support_order_count AS support
FROM product_associations pa
LEFT JOIN product_catalog pc ON pc.product_id = pa.product_id
LEFT JOIN product_catalog rpc ON rpc.product_id = pa.related_product_id
ORDER BY pa.support_order_count DESC, pa.score DESC,
         pa.confidence DESC, pa.product_id, pa.related_product_id
LIMIT 10;

\echo ''
\echo '================ 3) CHON CUSTOMER MAU ================'
SELECT customer_id AS demo_customer_id
FROM customer_recommendations
GROUP BY customer_id
ORDER BY COUNT(*) DESC, customer_id
LIMIT 1;
\gset

SELECT
    :demo_customer_id::int AS demo_customer_id,
    COUNT(*) AS total_products_bought,
    COUNT(*) FILTER (WHERE purchase_segment = 'frequently_bought') AS frequently_bought_products,
    COUNT(*) FILTER (WHERE purchase_segment = 'rarely_bought') AS rarely_bought_products
FROM customer_product_segments
WHERE customer_id = :demo_customer_id;

\echo ''
\echo '======== 3a) CUSTOMER - SAN PHAM THUONG MUA ========'
SELECT
    purchase_rank AS rank,
    product_id,
    LEFT(product_name, 58) AS product_name,
    order_count,
    total_quantity::numeric(18, 2) AS qty
FROM customer_product_segments
WHERE customer_id = :demo_customer_id
  AND purchase_segment = 'frequently_bought'
ORDER BY purchase_rank
LIMIT 10;

\echo ''
\echo '======== 3b) CUSTOMER - SAN PHAM IT MUA ========'
SELECT
    purchase_rank AS rank,
    product_id,
    LEFT(product_name, 58) AS product_name,
    order_count,
    total_quantity::numeric(18, 2) AS qty
FROM customer_product_segments
WHERE customer_id = :demo_customer_id
  AND purchase_segment = 'rarely_bought'
ORDER BY purchase_rank
LIMIT 10;

\echo ''
\echo '======== 3c-1) CUSTOMER - TOP 5 RECOMMEND CROSS-SELL ========'
SELECT
    recommendation_rank AS rank,
    recommended_product_id AS product_id,
    LEFT(recommended_product_name, 44) AS recommended_product,
    CASE recommendation_type
        WHEN 'new_cross_sell' THEN 'new'
        WHEN 'increase_low_purchase' THEN 'increase'
        ELSE recommendation_type
    END AS type,
    recommendation_score AS rec_score,
    confidence,
    support_order_count AS support
FROM customer_recommendations
WHERE customer_id = :demo_customer_id
ORDER BY recommendation_rank
LIMIT 5;

\echo ''
\echo '======== 3c-2) CUSTOMER - LY DO GOI Y ========'
SELECT
    recommendation_rank AS rank,
    reason_product_id AS because_product_id,
    LEFT(reason_product_name, 54) AS because_customer_buys,
    association_ranking_score AS assoc_score,
    association_score AS lift,
    seed_order_count AS customer_bought_times
FROM customer_recommendations
WHERE customer_id = :demo_customer_id
ORDER BY recommendation_rank
LIMIT 5;
