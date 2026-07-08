-- ============================================================
-- run_real_data_pipeline.sql
-- NHIỆM VỤ:   Chạy end-to-end pipeline trên CSV thật data/data_2026.csv:
--             ingest -> EDA -> schema -> function -> evaluation sweep
--             -> chọn min_support -> load product_associations theo
--             đúng khoảng ngày có trong CSV -> tạo customer-level outputs.
-- INPUT:      data/data_2026.csv; các file SQL active trong project.
-- OUTPUT:     order_lines, product_dim, product_catalog, orders,
--             order_items, evaluation_min_support_results,
--             product_associations, top_selling_products,
--             customer_product_stats, customer_product_segments,
--             customer_recommendations.
-- PHỤ THUỘC:  Chạy bằng psql từ thư mục project.
-- TRẠNG THÁI: active
-- ============================================================

\set ON_ERROR_STOP on
SET timezone = 'Asia/Ho_Chi_Minh';

\echo '== 1. Ingest CSV thật =='
\i data_ingestion.sql

\echo '== 2. EDA / exploration =='
\i 00_exploration.sql

\echo '== 3. Tự tính cutoff 80% theo thời gian đơn hàng =='
SELECT quote_literal(
    TO_TIMESTAMP(
        PERCENTILE_CONT(0.8) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM created_at))
    )
) AS cutoff
FROM orders;
\gset
\echo 'Cutoff dùng cho evaluation:' :cutoff

\echo '== 4. Setup schema + association function =='
\i 01_schema.sql
\i 02_compute_function_dic.sql

\echo '== 5. Evaluation sweep min_support + min_confidence =='
\i 04_evaluation_hitrate.sql

\echo '== 6. Chọn min_support/min_confidence theo kết quả evaluation =='
DO $$
DECLARE
    v_passing_threshold_count int;
BEGIN
    SELECT COUNT(*)
    INTO v_passing_threshold_count
    FROM evaluation_min_support_results
    WHERE model_hit_rate_at_5 > baseline_hit_rate_at_5;

    IF v_passing_threshold_count = 0 THEN
        RAISE EXCEPTION
            'Chưa có cặp min_support/min_confidence nào thắng baseline. Dừng trước production load; xem evaluation_min_support_results để tune tiếp.';
    END IF;
END $$;

SELECT
    min_support AS selected_min_support,
    min_confidence AS selected_min_confidence
FROM evaluation_min_support_results
WHERE model_hit_rate_at_5 > baseline_hit_rate_at_5
ORDER BY
    model_hit_rate_at_5 DESC,
    model_coverage_at_5 DESC,
    min_support DESC,
    min_confidence DESC
LIMIT 1;
\gset

SELECT *
FROM evaluation_min_support_results
WHERE min_support = :selected_min_support
  AND min_confidence = :selected_min_confidence;

\echo 'Selected min_support:' :selected_min_support ', min_confidence:' :selected_min_confidence

\echo '== 7. Load product_associations theo range thật của CSV =='
\i 03_production_load_and_refresh.sql
CALL refresh_product_associations_for_data_range(
    NULL,
    NULL,
    :selected_min_support,
    :selected_min_confidence
);

\echo '== 8. Tạo output customer-level =='
\i 06_customer_cross_sell_outputs.sql

\echo '== 9. Validation nhanh sau load =='
SELECT COUNT(*) AS product_association_rows
FROM product_associations;

SELECT COUNT(*) AS null_numeric_rows
FROM product_associations
WHERE score IS NULL OR confidence IS NULL OR support_order_count IS NULL;

SELECT COUNT(*) AS invalid_confidence_rows
FROM product_associations
WHERE confidence < 0 OR confidence > 1;

SELECT COUNT(*) AS self_loop_rows
FROM product_associations
WHERE product_id = related_product_id;

SELECT
    pa.product_id,
    pc.product_name,
    pa.related_product_id,
    rpc.product_name AS related_product_name,
    pa.score,
    pa.confidence,
    pa.support_order_count
FROM product_associations pa
LEFT JOIN product_catalog pc ON pc.product_id = pa.product_id
LEFT JOIN product_catalog rpc ON rpc.product_id = pa.related_product_id
ORDER BY pa.support_order_count DESC, pa.score DESC
LIMIT 20;
