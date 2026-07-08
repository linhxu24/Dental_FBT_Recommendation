-- ============================================================
-- run_real_data_customer_demo.sql
-- NHIỆM VỤ:   Chạy demo đầy đủ 3 output business trên CSV thật:
--             (1) top_selling_products,
--             (2) product_associations,
--             (3) customer_product_segments + customer_recommendations.
-- INPUT:      data/data_2026.csv; các file SQL active trong project.
-- OUTPUT:     Các bảng demo/report. File này KHÔNG dùng làm nghiệm thu
--             production vì vẫn load output kể cả khi hit-rate chưa
--             thắng baseline.
-- PHỤ THUỘC:  Chạy bằng psql từ thư mục project.
-- TRẠNG THÁI: active
-- ============================================================

\set ON_ERROR_STOP on
SET timezone = 'Asia/Ho_Chi_Minh';
SET client_min_messages = warning;
\pset pager off

\echo 'Dang build demo data, output chi tiet duoc ghi vao /tmp/dental_fbt_customer_demo_build.log'
\o /tmp/dental_fbt_customer_demo_build.log

\echo '== 1. Ingest CSV thật =='
\i data_ingestion.sql

\echo '== 2. Setup schema + association function =='
\i 01_schema.sql
\i 02_compute_function_dic.sql

\echo '== 3. Tự tính cutoff 80% và chạy evaluation để tham khảo =='
SELECT quote_literal(
    TO_TIMESTAMP(
        PERCENTILE_CONT(0.8) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM created_at))
    )
) AS cutoff
FROM orders;
\gset
\i 04_evaluation_hitrate.sql

\echo '== 4. Chọn min_support/min_confidence tốt nhất hiện có, kể cả khi chưa thắng baseline =='
SELECT
    min_support AS selected_min_support,
    min_confidence AS selected_min_confidence
FROM evaluation_min_support_results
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

\echo 'Selected demo min_support:' :selected_min_support ', min_confidence:' :selected_min_confidence

\echo '== 5. Load product_associations theo range thật của CSV =='
\i 03_production_load_and_refresh.sql
CALL refresh_product_associations_for_data_range(
    NULL,
    NULL,
    :selected_min_support,
    :selected_min_confidence
);

\echo '== 6. Tạo đủ output business-level/customer-level =='
\set suppress_customer_output 1
\i 06_customer_cross_sell_outputs.sql
\unset suppress_customer_output

\o
SET client_min_messages = notice;

\echo 'Build xong. Ben duoi la output demo da rut gon, de doc hon.'
\i demo/03_customer_level_readable_demo.sql
