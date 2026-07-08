-- ============================================================
-- run_mock_demo.sql
-- NHIỆM VỤ:   Chạy toàn bộ pipeline trên mock data: tạo dữ liệu,
--             tạo schema/function, evaluation, production load, demo.
-- INPUT:      PostgreSQL database trống hoặc database lab.
-- OUTPUT:     mock_data schema, product_associations,
--             evaluation_min_support_results, demo comparison.
-- PHỤ THUỘC:  Các file SQL trong project.
-- TRẠNG THÁI: active
-- ============================================================

\i mock_data/00_create_mock_data.sql
SET search_path TO mock_data, public;

\i 00_exploration.sql
\i 01_schema.sql
\i 02_compute_function_dic.sql
\i 04_evaluation_hitrate.sql
\i 03_production_load_and_refresh.sql

SELECT *
FROM evaluation_min_support_results
ORDER BY min_support;

SELECT COUNT(*) AS product_association_rows
FROM product_associations;

\i demo/02_single_table_comparison.sql
